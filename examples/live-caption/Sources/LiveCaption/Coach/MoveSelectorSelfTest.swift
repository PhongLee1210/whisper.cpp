import Foundation

/// Checks for the v2 agent layer: the move selector's rules, the agenda
/// tracker's auto-marking and manual override, the move outlines with quoted
/// note items, the note excerpt, and the model card with a stub model.
@MainActor
enum MoveSelectorSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("selector: a question put to me suggests answer", answerRuleCheck()),
            ("selector: wrap cues in the last 60 s suggest wrap; older cues do not", wrapRuleCheck()),
            ("selector: an open risk overlapping the talk suggests risk with the item", riskRuleCheck()),
            ("selector: an open non-risk item suggests raise", raiseRuleCheck()),
            ("selector: clarify cues suggest clarify", clarifyRuleCheck()),
            ("selector: otherwise the playbook default, clamped to its moves", defaultAndClampCheck()),
            ("agenda: my speech auto-marks likely raised with a timestamp", agendaAutoCheck()),
            ("agenda: manual toggles win over auto-marking", agendaManualCheck()),
            ("planner: move outlines quote the note item and lead with playbook stems", moveOutlineCheck()),
            ("pipeline: the note excerpt puts the chosen item first, capped", excerptCheck()),
            ("pipeline: model card reads the note and keeps its grounding", modelCardCheck()),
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

    private static func u(_ speaker: String, _ start: Double, _ text: String) -> CoachUtterance {
        CoachUtterance(speaker: speaker, isMe: speaker == "Me", start: start, end: start + 5, text: text)
    }

    /// design-review: answer, clarify, risk, pushback, propose, wrap; default clarify.
    private static var playbook: Playbook {
        PlaybookParser.parse(PlaybookTexts.designReview)!
    }

    private static let noteText = """
    playbook: design-review
    # Goals
    - Ship the new cache by Friday
    # Risks
    - Warm-up time doubles first requests
    # Questions to ask
    - Who owns the migration script?
    """

    private static var noteItems: [NoteItem] {
        NoteParser.parse(noteText).items
    }

    // MARK: - Selector rules

    private static func answerRuleCheck() -> String? {
        let context = CoachContext.build([u("Anna", 0, "What do you think about the migration?")])
        let suggestion = MoveSelector.suggest(context: context, openItems: [], playbook: playbook)
        if suggestion.move != .answer { return "move \(suggestion.move)" }
        if suggestion.item != nil { return "item \(String(describing: suggestion.item))" }
        return nil
    }

    private static func wrapRuleCheck() -> String? {
        let fresh = CoachContext.build([
            u("Anna", 0, "We covered the cache. Okay, so let's wrap up and list the action items."),
        ])
        if MoveSelector.suggest(context: fresh, openItems: [], playbook: playbook).move != .wrap {
            return "fresh wrap cue should suggest wrap"
        }

        // The wrap cue is minutes old: only the last 60 s count.
        let stale = CoachContext.build([
            u("Anna", 0, "So let's wrap up and list the action items."),
            u("Ben", 400, "Back to the budget for a moment."),
        ])
        let suggestion = MoveSelector.suggest(context: stale, openItems: [], playbook: playbook)
        if suggestion.move != .clarify { return "stale cue gave \(suggestion.move), want the default clarify" }
        return nil
    }

    private static func riskRuleCheck() -> String? {
        let context = CoachContext.build([
            u("Anna", 0, "The first request after deploy is slow. Something about warm-up time and the cache."),
        ])
        let open = noteItems.risksFirst()
        let suggestion = MoveSelector.suggest(context: context, openItems: open, playbook: playbook)
        if suggestion.move != .risk { return "move \(suggestion.move)" }
        guard let item = suggestion.item else { return "no item" }
        if item.kind != .risk { return "kind \(item.kind)" }
        if !item.text.contains("Warm-up") { return "text \(item.text)" }
        return nil
    }

    private static func raiseRuleCheck() -> String? {
        // one-on-one turns the raise move on; design-review does not.
        let playbook = PlaybookParser.parse(PlaybookTexts.oneOnOne)!
        let context = CoachContext.build([
            u("Anna", 0, "Someone should own the migration script, it is still unassigned."),
        ])
        // Only the question item is open.
        let questionItem = noteItems.first { $0.kind == .question }!
        let suggestion = MoveSelector.suggest(context: context, openItems: [questionItem], playbook: playbook)
        if suggestion.move != .raise { return "move \(suggestion.move)" }
        if suggestion.item?.id != questionItem.id { return "item \(String(describing: suggestion.item))" }

        // Without the move in the playbook, the suggestion clamps to the default.
        let clamped = MoveSelector.suggest(
            context: context, openItems: [questionItem], playbook: self.playbook
        )
        if clamped.move != .clarify { return "clamped \(clamped.move), want clarify" }
        return nil
    }

    private static func clarifyRuleCheck() -> String? {
        let context = CoachContext.build([u("Anna", 0, "We need this done soon, somehow.")])
        let suggestion = MoveSelector.suggest(context: context, openItems: [], playbook: playbook)
        if suggestion.move != .clarify { return "move \(suggestion.move)" }
        return nil
    }

    private static func defaultAndClampCheck() -> String? {
        let context = CoachContext.build([u("Anna", 0, "We talked about the budget numbers.")])
        let suggestion = MoveSelector.suggest(context: context, openItems: [], playbook: playbook)
        if suggestion.move != .clarify { return "default \(suggestion.move), want clarify" }

        // A playbook without answer clamps the answer suggestion to its default.
        let tiny = Playbook(id: "tiny", title: "Tiny", moves: [.raise, .clarify], defaultMove: .raise, template: "", stems: [:])
        let asked = CoachContext.build([u("Anna", 0, "What do you think?")])
        let clamped = MoveSelector.suggest(context: asked, openItems: [], playbook: tiny)
        if clamped.move != .raise { return "clamped \(clamped.move), want raise" }
        if clamped.item != nil { return "clamped suggestion kept an item" }
        return nil
    }

    // MARK: - Agenda tracker

    private static func agendaAutoCheck() -> String? {
        let items = noteItems
        let tracker = AgendaTracker()
        tracker.reset(items: items, sessionStart: 0)
        tracker.autoMark(
            myUtterances: [u("Me", 10, "About the warm-up time, it doubles our first requests, so users wait longer.")],
            items: items
        )
        let risk = tracker.records.first { $0.id == items.first { $0.kind == .risk }!.id }!
        if risk.state != .likelyRaised { return "risk state \(risk.state)" }
        if risk.raisedAt != 10 { return "raisedAt \(String(describing: risk.raisedAt))" }
        if risk.manual { return "auto-mark should not be manual" }
        let goal = tracker.records.first { $0.id == items.first { $0.kind == .goal }!.id }!
        if goal.state != .open { return "uncovered goal became \(goal.state)" }
        if !tracker.openItems(in: items).contains(items.first { $0.kind == .goal }!) {
            return "open items lost the goal"
        }
        return nil
    }

    private static func agendaManualCheck() -> String? {
        let items = noteItems
        let tracker = AgendaTracker()
        tracker.reset(items: items, sessionStart: 0)
        let riskID = items.first { $0.kind == .risk }!.id

        // One click undoes an auto mark; auto-marking cannot restore it.
        tracker.autoMark(
            myUtterances: [u("Me", 10, "The warm-up time doubles first requests, as I said.")],
            items: items
        )
        tracker.toggle(riskID)
        if tracker.records.first { $0.id == riskID }!.state != .unraised { return "undo should mark unraised" }
        tracker.autoMark(
            myUtterances: [u("Me", 20, "Again, warm-up time doubles first requests.")],
            items: items
        )
        if tracker.records.first { $0.id == riskID }!.state != .unraised { return "auto-mark overrode the manual undo" }

        // open → raised → open, all manual.
        tracker.toggle(riskID)
        if tracker.records.first { $0.id == riskID }!.state != .raised { return "re-raise failed" }
        tracker.toggle(riskID)
        if tracker.records.first { $0.id == riskID }!.state != .open { return "second undo failed" }
        return nil
    }

    // MARK: - Planner and pipeline

    private static func moveOutlineCheck() -> String? {
        let riskItem = noteItems.first { $0.kind == .risk }!
        let outline = Planner.outline(
            move: .risk, item: riskItem, shape: .opinion,
            talk: "the deploy is slow because of warm-up",
            playbookStems: ["One risk I want to flag is …"]
        )
        if outline.map(\.label) != ["Risk", "Impact", "Need"] { return "labels \(outline.map(\.label))" }
        if outline.first?.hint != "your risk: Warm-up time doubles first requests" {
            return "hint \(outline.first?.hint ?? "none")"
        }
        if outline.first?.stems.first != "One risk I want to flag is …" { return "playbook stem not leading" }
        if outline.first!.stems.count > 3 { return "too many stems \(outline.first!.stems)" }
        if let empty = outline.first(where: { $0.stems.isEmpty }) { return "\(empty.label) has no stems" }
        let stems = outline.flatMap(\.stems)
        if Set(stems).count != stems.count { return "repeated stem" }

        // The answer move keeps the v1 shapes.
        let answer = Planner.outline(move: .answer, item: riskItem, shape: .status, talk: "where are we")
        if answer != Planner.outline(.status, talk: "where are we") { return "answer should delegate to shapes" }

        // Without an item the static hint shows.
        let plain = Planner.outline(move: .risk, item: nil, shape: .opinion, talk: "risk")
        if plain.first?.hint != "the risk, in one line" { return "static hint \(plain.first?.hint ?? "none")" }
        return nil
    }

    private static func excerptCheck() -> String? {
        let items = noteItems.risksFirst()
        guard let excerpt = CoachPipeline.noteExcerpt(item: items.first, openItems: items) else {
            return "no excerpt"
        }
        if !excerpt.hasPrefix("risk: Warm-up time doubles first requests") { return "chosen item not first: \(excerpt)" }
        if excerpt.components(separatedBy: "\n").count != 3 { return "lines \(excerpt)" }

        // Cap: many long items keep the excerpt under the limit, cut at a line.
        let long = (0..<30).map { NoteItem(id: "i\($0)", text: String(repeating: "word ", count: 30) + "n\($0)", kind: .other, section: "S") }
        guard let capped = CoachPipeline.noteExcerpt(item: long[0], openItems: long) else { return "no capped excerpt" }
        if capped.count > CoachPipeline.noteExcerptLimit { return "size \(capped.count)" }
        if !capped.hasPrefix("item: word word") { return "cap lost the chosen item" }
        if capped.contains("n29") { return "cap kept the last item" }
        return nil
    }

    /// A stub model so the pipeline's model path runs without Apple
    /// Intelligence. Thread-safe: the pipeline runs on a detached task while
    /// the check blocks the main thread.
    private final class StubCoachModel: CoachModel, @unchecked Sendable {
        private let lock = NSLock()
        private var prompts: [String] = []
        private let output: String

        init(output: String) {
            self.output = output
        }

        private func record(_ prompt: String) {
            lock.lock()
            defer { lock.unlock() }
            prompts.append(prompt)
        }

        var recordedPrompts: [String] {
            lock.lock()
            defer { lock.unlock() }
            return prompts
        }

        func respond(instructions: String, prompt: String) async throws -> String {
            record(prompt)
            return output
        }
    }

    /// Boxes the card built off the main actor.
    private final class CardBox: @unchecked Sendable {
        var card: CoachCard?
    }

    private static func modelCardCheck() -> String? {
        let context = CoachContext.build([
            u("Anna", 0, "The first request after deploy is slow because of the warm-up."),
        ])
        let open = noteItems.risksFirst()
        let strip = open.prefix(3).map { CardNoteItem(item: $0, likelyRaised: false) }
        let noteInput = CoachPipeline.NoteInput(parsed: NoteParser.parse(noteText), openItems: open, stripItems: Array(strip))
        let suggested = MoveSelector.Suggestion(move: .risk, item: open.first)
        let playbook = self.playbook
        let stub = StubCoachModel(output: "QUESTION: none\nSHAPE: status\nPOINT: The cache warm-up doubles first requests")
        let box = CardBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            box.card = await CoachPipeline.modelCard(
                context, note: noteInput, playbook: playbook, move: .risk, suggested: suggested, model: stub
            )
            semaphore.signal()
        }
        semaphore.wait()

        guard let card = box.card else { return "model card did not run" }
        if stub.recordedPrompts.isEmpty { return "model not called" }
        guard let prompt = stub.recordedPrompts.first else { return "no prompt" }
        if !prompt.contains("The listener's meeting note:") { return "prompt has no note" }
        if !prompt.contains("risk: Warm-up time doubles first requests") { return "prompt has no item" }

        if card.source != .onDevice { return "source \(card.source)" }
        if card.move != .risk || card.suggested != .risk { return "move \(card.move) suggested \(card.suggested)" }
        if card.item?.kind != .risk { return "card item \(String(describing: card.item))" }
        if card.moves != playbook.moves { return "card moves \(card.moves)" }
        if card.openItems.map(\.item.kind) != [.risk, .question, .goal] { return "open items \(card.openItems.map(\.item.kind))" }
        // The point is grounded in the note (not the transcript alone).
        if !card.analysis.keyPoints.contains("The cache warm-up doubles first requests") {
            return "points \(card.analysis.keyPoints)"
        }
        if card.outline.first?.hint != "your risk: Warm-up time doubles first requests" { return "outline hint" }
        return nil
    }
}
