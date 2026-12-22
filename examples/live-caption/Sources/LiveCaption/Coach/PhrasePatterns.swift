import Foundation

/// What a sentence stem helps the speaker do.
enum PhraseRole: String, Sendable, CaseIterable {
    /// Say back what the others asked, before answering.
    case restate
    /// Restate or check what was asked before answering.
    case clarify
    /// Take a position / open the answer.
    case open
    /// Add structure: contrast, compare, condition, sequence.
    case organize
    /// Say the same idea again in other words.
    case rephrase
    /// Suggest an action or a way forward.
    case propose
    /// Soften disagreement or bad news.
    case soften
    /// Close the answer and hand the turn back.
    case close
}

/// One sentence stem. `stem` keeps "…" where the speaker fills in their own words;
/// the coach never fills the slots.
struct PhrasePattern: Sendable, Equatable, Identifiable {
    /// Number of the matching pattern in the "100 common phrases and sentence patterns"
    /// list on basicenglishspeaking.com, or 0 for stems added here.
    let id: Int
    let stem: String
    let roles: Set<PhraseRole>
    /// Lowercased words in the others' talk that make this stem a better fit.
    let cues: [String]
    /// Example written for this app (not copied from the source site).
    let example: String
}

/// Pattern stems grouped by role. Stems follow the pattern titles of the source list
/// (short, generic phrases); every example sentence is original to this app.
enum PhraseCatalog {
    static let all: [PhrasePattern] = [
        // Clarify
        p(83, "What do you mean by …?", [.clarify], ["mean", "define", "exactly"], "What do you mean by \"done\" for this sprint?"),
        p(1, "Are you sure …?", [.clarify], ["sure", "certain", "always", "never"], "Are you sure the deadline is fixed?"),
        p(11, "Do you agree that …?", [.clarify, .close], ["agree", "align", "consensus"], "Do you agree that the risk is mostly on the data side?"),
        p(62, "I wonder if …", [.clarify, .soften], ["maybe", "might", "unclear"], "I wonder if we need the full migration at all."),
        p(87, "What if …?", [.clarify, .propose], ["if", "risk", "fail", "worst"], "What if the vendor misses the date?"),
        p(0, "So what you're asking is …", [.restate, .clarify], [], "So what you're asking is whether we can ship in May."),
        p(0, "If I understand correctly, …", [.restate, .clarify], [], "If I understand correctly, the blocker is the API quota."),

        // Open
        p(4, "As far as … is concerned, …", [.open], ["regarding", "about", "concerned", "opinion", "think"], "As far as testing is concerned, we're in good shape."),
        p(66, "Now that I think about it, …", [.open, .rephrase], ["think", "remember", "recall"], "Now that I think about it, we tried this last year."),
        p(49, "I'm thinking about …", [.open], ["plan", "idea", "consider"], "I'm thinking about splitting the release in two."),
        p(30, "I bet …", [.open], ["guess", "predict", "expect"], "I bet most users won't notice the change."),
        p(59, "It may surprise you, but …", [.open], ["surprise", "expect", "assume"], "It may surprise you, but the old version was faster."),
        p(56, "It's said that …", [.open], ["heard", "people", "rumor", "reported"], "It's said that the new chip doubles battery life."),
        p(51, "It is … that …", [.open, .organize], ["important", "key", "main"], "It is the onboarding step that loses most users."),

        // Organize
        p(69, "On one hand …, on the other hand …", [.organize], ["but", "tradeoff", "trade-off", "pros", "cons", "however"], "On one hand it's cheaper, on the other hand it's slower."),
        p(8, "Compared to …, …", [.organize], ["compare", "versus", "vs", "than", "better", "worse", "difference"], "Compared to last quarter, support tickets are down."),
        p(22, "Not only …, but also …", [.organize], ["also", "both", "and"], "It's not only faster, but also easier to test."),
        p(54, "It's not that …, but …", [.organize, .rephrase, .soften], ["problem", "issue", "concern"], "It's not that I disagree, but the timing worries me."),
        p(6, "But this doesn't mean that …", [.organize, .soften], ["mean", "so", "therefore"], "But this doesn't mean that we drop the feature."),
        p(75, "The more …, the more …", [.organize], ["more", "scale", "grow", "increase"], "The more users we add, the more the cache matters."),
        p(20, "Either … or …", [.organize, .propose], ["either", "choose", "option", "decide"], "Either we cut scope or we move the date."),
        p(95, "Whether or not …, …", [.organize], ["whether", "regardless", "anyway"], "Whether or not we get budget, we need a plan."),
        p(67, "Once you …, …", [.organize], ["after", "once", "then", "step"], "Once you see the logs, the cause is obvious."),
        p(100, "You only have to … in order to …", [.organize, .propose], ["need", "only", "just", "simple"], "You only have to change one flag in order to test it."),
        p(72, "Thanks to …, …", [.organize], ["because", "thanks", "due", "result"], "Thanks to the new cache, pages load in half the time."),
        p(71, "Speaking of …, …", [.organize], ["speaking", "mentioned", "topic"], "Speaking of hiring, we still need a designer."),
        p(7, "By the way, …", [.organize], [], "By the way, the demo is moved to Friday."),
        p(64, "No matter what …, …", [.organize], ["whatever", "anything", "regardless"], "No matter what we pick, we need tests first."),

        // Rephrase
        p(88, "What I'm trying to say is …", [.rephrase], [], "What I'm trying to say is the plan is too tight."),
        p(0, "In other words, …", [.rephrase, .restate], [], "In other words, we need one more week."),
        p(0, "To put it simply, …", [.rephrase], [], "To put it simply, it works but it's slow."),

        // Propose
        p(24, "How about …?", [.propose], ["suggest", "idea", "should", "could"], "How about a short check-in on Thursday?"),
        p(96, "Why not …?", [.propose], ["why", "should", "could"], "Why not ship it behind a flag?"),
        p(16, "Shouldn't we …?", [.propose, .soften], ["should", "need"], "Shouldn't we ask legal first?"),
        p(79, "We'd better …", [.propose], ["deadline", "urgent", "soon", "risk"], "We'd better tell the client today."),
        p(80, "We may as well …", [.propose], ["anyway", "already", "since"], "We may as well update the docs while we're at it."),
        p(63, "I would rather … than …", [.propose, .open], ["prefer", "rather", "instead", "option"], "I would rather slip a week than ship it broken."),

        // Soften
        p(45, "I'm afraid …", [.soften], ["bad", "problem", "can't", "cannot", "delay", "late"], "I'm afraid the numbers aren't ready yet."),
        p(33, "I can't say …", [.soften], ["sure", "know", "certain"], "I can't say for sure until we test it."),
        p(48, "I'm not really happy with …", [.soften], ["quality", "happy", "concern", "issue"], "I'm not really happy with the error rate."),
        p(40, "I have no idea …, but …", [.soften], ["know", "idea", "why"], "I have no idea why it fails, but I can find out."),

        // Close
        p(43, "I'll let you know …", [.close], ["update", "follow", "know", "later"], "I'll let you know by Friday."),
        p(57, "It's up to …", [.close], ["decide", "choice", "decision"], "It's up to the product team in the end."),
        p(47, "I'm looking forward to …", [.close], ["next", "future", "launch"], "I'm looking forward to the pilot results."),
        p(73, "Thank you for …", [.close], ["thanks", "presentation", "share", "explain"], "Thank you for walking us through the numbers."),
        p(44, "I'd be grateful if …", [.close, .propose], ["help", "send", "share"], "I'd be grateful if you could send the slides."),
        p(0, "So, in short, …", [.close], [], "So, in short, yes, but not before May."),

        // Move stems (v2): openers for the proactive moves. Original to this app.
        p(0, "Can I add one thing? …", [.open], ["add", "item", "topic", "bring"], "Can I add one thing? The cache doubles warm-up time."),
        p(0, "One risk I want to flag is …", [.open, .soften], ["risk", "flag", "concern", "issue"], "One risk I want to flag is the failover being untested."),
        p(0, "If that happens, …", [.organize], ["if", "happen", "worst", "fail"], "If that happens, the launch slips a week."),
        p(0, "What I need is …", [.propose], ["need", "help", "support", "ask"], "What I need is one more engineer for two days."),
        p(0, "I agree that …, but …", [.soften, .organize], ["agree", "but", "concern", "however"], "I agree that it's cheaper, but the delay costs more."),
        p(0, "I'd like to propose …", [.propose, .open], ["propose", "suggest", "plan", "idea"], "I'd like to propose shipping behind a flag."),
        p(0, "Let me play back what we agreed: …", [.restate, .close], ["agree", "decide", "recap", "summary"], "Let me play back what we agreed: one owner per item."),
        p(0, "We're currently blocked on …", [.soften], ["block", "stuck", "wait", "delay"], "We're currently blocked on the vendor's API key."),
        p(0, "Before we move on, …", [.open, .close], ["next", "move", "before", "wait"], "Before we move on, the migration still needs an owner."),
    ]

    static func pattern(stem: String) -> PhrasePattern? {
        all.first { $0.stem == stem }
    }

    /// Up to `limit` stems with `role`, best cue match against `text` first; catalog
    /// order breaks ties so the result is stable.
    static func pick(_ role: PhraseRole, for text: String, limit: Int, excluding used: Set<String> = []) -> [PhrasePattern] {
        let words = Set(tokenize(text))
        let candidates = all.enumerated().filter { $0.element.roles.contains(role) && !used.contains($0.element.stem) }
        let scored = candidates.map { entry -> (score: Int, index: Int, pattern: PhrasePattern) in
            let hits = entry.element.cues.filter { words.contains($0) }.count
            return (hits, entry.offset, entry.element)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map(\.pattern)
    }

    static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && $0 != "'" && $0 != "-" }
            .map(String.init)
    }

    private static func p(_ id: Int, _ stem: String, _ roles: Set<PhraseRole>, _ cues: [String], _ example: String) -> PhrasePattern {
        PhrasePattern(id: id, stem: stem, roles: roles, cues: cues, example: example)
    }
}
