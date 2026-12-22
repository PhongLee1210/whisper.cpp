import Foundation

/// Checks for the reply coach's rule agents (no language model involved).
enum CoachSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("phrase catalog: stems have a slot, numbered ids are unique", catalogCheck()),
            ("context: the others' talk since my last turn", contextSinceMeCheck()),
            ("context: I spoke last, so the run before my turn, and my turn to rephrase", contextMeLastCheck()),
            ("context: trimmed to the newest talk within budget", contextTrimCheck()),
            ("analyst rules: question, shape and whole-word cues", analystRulesCheck()),
            ("analyst parse: lines, junk, unknown shape, made-up points dropped", analystParseCheck()),
            ("planner: every step has stems, none repeated", plannerCheck()),
            ("guard: openings keep a slot, finished sentences rejected", guardCheck()),
            ("transcript file parse", cliParseCheck()),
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

    private static func catalogCheck() -> String? {
        if let bad = PhraseCatalog.all.first(where: { !$0.stem.contains("…") }) { return "no slot: \(bad.stem)" }
        let numbered = PhraseCatalog.all.map(\.id).filter { $0 != 0 }
        if Set(numbered).count != numbered.count { return "duplicate ids" }
        for role in PhraseRole.allCases where PhraseCatalog.pick(role, for: "", limit: 2).count < 2 {
            return "role \(role) has fewer than 2 stems"
        }
        if PhraseCatalog.pick(.organize, for: "which is better compared to last year", limit: 1).first?.id != 8 {
            return "cue words should rank 'Compared to' first"
        }
        return nil
    }

    private static func contextSinceMeCheck() -> String? {
        let context = CoachContext.build([
            u("Anna", 0, "Old topic."),
            u("Me", 10, "My earlier answer."),
            u("Anna", 20, "New point one."),
            u("Ben", 30, "New point two?"),
        ])
        if context.others.map(\.text) != ["New point one.", "New point two?"] {
            return "others \(context.others.map(\.text))"
        }
        if context.myLast != "My earlier answer." { return "myLast \(String(describing: context.myLast))" }
        if context.coveredSeconds != 15 { return "covered \(context.coveredSeconds)" }
        return nil
    }

    private static func contextMeLastCheck() -> String? {
        let context = CoachContext.build([
            u("Me", 0, "Hello."),
            u("Anna", 10, "How is it going?"),
            u("Me", 20, "So the thing is, it is slow."),
        ])
        if context.others.map(\.text) != ["How is it going?"] { return "others \(context.others.map(\.text))" }
        if context.myLast != "So the thing is, it is slow." { return "myLast \(String(describing: context.myLast))" }

        let stale = CoachContext.build([u("Me", 0, "Old."), u("Anna", 500, "Anything else?")])
        if stale.myLast != nil { return "a turn 500 s old should not be rephrased" }
        return nil
    }

    private static func contextTrimCheck() -> String? {
        let long = (0..<40).map { u("Anna", Double($0) * 10, "Sentence number \($0) is here.") }
        let context = CoachContext.build(long, maxChars: 200)
        let size = context.others.reduce(0) { $0 + $1.speaker.count + 2 + $1.text.count + 1 }
        if size > 200 { return "size \(size)" }
        if context.others.last?.text != "Sentence number 39 is here." { return "newest line lost" }
        let tail = CoachContext.tail(of: "First part. Second part is longer than the first.", maxChars: 40)
        if tail != "Second part is longer than the first." { return "tail \(tail)" }
        return nil
    }

    private static func analystRulesCheck() -> String? {
        let decide = CoachContext.build([u("Anna", 0, "We have two options for the sync service. Should we patch now or go with the rebuild?")])
        let a = Analyst.rules(decide)
        if a.question != "Should we patch now or go with the rebuild?" { return "question \(String(describing: a.question))" }
        if a.shape != .decide { return "shape \(a.shape), want decide" }

        // "or the" must not match inside "for the".
        let status = Analyst.guessShape(question: "Are we still on track for the end of the month?", text: "How is the migration going?")
        if status != .status { return "shape \(status), want status" }

        let short = Analyst.guessShape(question: nil, text: "Okay, hmm.")
        if short != .clarify { return "short talk with no question: \(short), want clarify" }
        return nil
    }

    private static func analystParseCheck() -> String? {
        let source = "Daily active users grew twelve percent. Support tickets doubled. Patch costs three weeks."
        let fallback = CoachAnalysis(question: nil, shape: .opinion, keyPoints: ["fallback"])
        let output = """
        Sure! Here you go:
        QUESTION: none
        SHAPE: Decide.
        - POINT: Daily active users grew twelve percent.
        POINT: The migration is delayed by two months.
        2. OPTION: Patch, three weeks
        """
        let a = Analyst.parse(output, fallback: fallback, sources: [source])
        if a.question != nil { return "question should be nil" }
        if a.shape != .decide { return "shape \(a.shape)" }
        if a.keyPoints != ["Daily active users grew twelve percent."] { return "points \(a.keyPoints)" }
        if a.options != ["Patch, three weeks"] { return "options \(a.options)" }

        let junk = Analyst.parse("SHAPE: banana", fallback: fallback, sources: [source])
        if junk.shape != .opinion || junk.keyPoints != ["fallback"] { return "junk should fall back" }

        let literal = CoachAnalysis(question: "Should we patch?", shape: .decide, keyPoints: [])
        let kept = Analyst.parse("QUESTION: What should we do with support tickets?", fallback: literal, sources: [source])
        if kept.question != "Should we patch?" { return "literal question should win, got \(String(describing: kept.question))" }
        return nil
    }

    private static func plannerCheck() -> String? {
        for shape in AnswerShape.allCases {
            let outline = Planner.outline(shape, talk: "we need to decide which option is better")
            if outline.count < 3 { return "\(shape): \(outline.count) steps" }
            if let empty = outline.first(where: { $0.stems.isEmpty }) { return "\(shape): \(empty.label) has no stems" }
            let stems = outline.flatMap(\.stems)
            if Set(stems).count != stems.count { return "\(shape): repeated stem" }
        }
        return nil
    }

    private static func guardCheck() -> String? {
        let cases: [(String, Bool, String?)] = [
            ("- The main reason is …", true, "The main reason is …"),
            ("1. Put simply, we", true, "Put simply, we …"),
            ("The backfill is delayed, …", true, "The backfill is delayed …"),
            ("We… the backfill is slow…", true, nil),
            ("We are late because the index is missing.", false, nil),
            ("This line has far too many words to be a short opening …", true, nil),
            ("On one hand …, on the other hand …", false, "On one hand …, on the other hand …"),
        ]
        for (input, single, want) in cases {
            let got = Guard.stem(input, singleSlot: single)
            if got != want { return "stem(\(input)) = \(String(describing: got)), want \(String(describing: want))" }
        }
        // One-word line dropped, case-insensitive duplicate dropped, capped at 3.
        let parsed = Rephraser.parse("- A …\n- Put simply …\n- put SIMPLY …\n- In short, …\n- Extra one …\n- Fourth kept one …")
        if parsed != ["Put simply …", "In short …", "Extra one …"] { return "rephrase parse \(parsed)" }
        if Guard.isGrounded("The migration is delayed by two months", in: "How is the migration going?") {
            return "made-up point passed grounding"
        }
        return nil
    }

    private static func cliParseCheck() -> String? {
        let parsed = CoachCLI.parse("Anna: Hi there\nno colon line\nYou: Hello\nBen:\n")
        if parsed.map(\.speaker) != ["Anna", "Me"] { return "speakers \(parsed.map(\.speaker))" }
        if parsed.map(\.isMe) != [false, true] { return "isMe \(parsed.map(\.isMe))" }
        return nil
    }
}
