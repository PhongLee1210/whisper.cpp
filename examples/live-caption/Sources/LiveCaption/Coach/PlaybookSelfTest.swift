import Foundation

/// Checks for the playbook layer: parsing, the built-in set, and the
/// built-in + user-file merge. Fixtures live in throwaway temp folders.
@MainActor
enum PlaybookSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("playbook parse: front matter, template and stems blocks", parseCheck()),
            ("playbook parse: bad front matter is rejected", invalidCheck()),
            ("built-in playbooks: six, unique ids, valid moves and default", builtInsCheck()),
            ("playbook library: user override replaces, extras append, broken falls back", libraryCheck()),
            ("playbook slug: lowercase, dashed", slugCheck()),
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

    private static func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybookSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func parseCheck() -> String? {
        let markdown = """
        ---
        id: design-review
        title: Design review
        moves: answer, clarify, risk, pushback, propose, wrap
        default: clarify
        ---
        # Goals
        -
        # My status
        -

        ## stems: risk
        - One risk I want to flag is …
        - If that happens
        ## stems: wrap
        - So, to summarize
        """
        guard let playbook = PlaybookParser.parse(markdown) else { return "did not parse" }
        if playbook.id != "design-review" { return "id \(playbook.id)" }
        if playbook.title != "Design review" { return "title \(playbook.title)" }
        if playbook.moves != [.answer, .clarify, .risk, .pushback, .propose, .wrap] { return "moves \(playbook.moves)" }
        if playbook.defaultMove != .clarify { return "default \(playbook.defaultMove)" }
        if playbook.template != "# Goals\n-\n# My status\n-" { return "template \(playbook.template.debugDescription)" }
        if playbook.stems[.risk] != ["One risk I want to flag is …", "If that happens …"] {
            return "risk stems \(String(describing: playbook.stems[.risk]))"
        }
        if playbook.stems[.wrap] != ["So, to summarize …"] { return "wrap stems \(String(describing: playbook.stems[.wrap]))" }
        if playbook.stems[.raise] != nil { return "unexpected raise stems" }
        return nil
    }

    private static func invalidCheck() -> String? {
        if PlaybookParser.parse("# Just a template\n- item") != nil { return "no front matter should not parse" }
        if PlaybookParser.parse("---\ntitle: No id\n---\n- x") != nil { return "missing id should not parse" }
        if PlaybookParser.parse("---\nid: x\n---\n- y") != nil { return "no moves should not parse" }
        if PlaybookParser.parse("---\nid: x\nmoves: banana\n---\n- y") != nil { return "unknown moves should not parse" }
        let unknownDefault = PlaybookParser.parse("---\nid: x\nmoves: raise, wrap\ndefault: answer\n---\n- y")
        if unknownDefault?.defaultMove != .raise { return "default outside moves should fall back to first" }
        return nil
    }

    private static func builtInsCheck() -> String? {
        let builtIns = PlaybookLibrary.builtIns
        if builtIns.count != 6 { return "count \(builtIns.count)" }
        if Set(builtIns.map(\.id)).count != 6 { return "duplicate ids" }
        for playbook in builtIns {
            if playbook.moves.count < 4 { return "\(playbook.id): only \(playbook.moves.count) moves" }
            if !playbook.moves.contains(playbook.defaultMove) { return "\(playbook.id): default not in moves" }
            if playbook.template.isEmpty { return "\(playbook.id): empty template" }
            if !playbook.template.contains("#") { return "\(playbook.id): template has no heading" }
            for move in playbook.moves where Move.of(move).steps.isEmpty && move != .answer {
                return "\(playbook.id): move \(move.rawValue) has no outline steps"
            }
        }
        let library = PlaybookLibrary(userRoot: makeRoot())
        if let playbook = library.playbook(id: "design-review"), playbook.id != "design-review" {
            return "lookup \(playbook.id)"
        }
        if library.playbook(id: "Design Review")?.id != "design-review" { return "lookup should slug the id" }
        if library.playbook(id: "missing") != nil { return "unknown id should be nil" }
        return nil
    }

    private static func libraryCheck() -> String? {
        let root = makeRoot()
        let override = """
        ---
        id: design-review
        title: Our design review
        moves: answer, clarify, risk
        default: answer
        ---
        # Our goals
        -
        """
        try? override.write(to: root.appendingPathComponent("a-override.md"), atomically: true, encoding: .utf8)
        let extra = """
        ---
        id: retro
        title: Retro
        moves: raise, clarify, wrap
        default: raise
        ---
        # Went well
        -
        """
        try? extra.write(to: root.appendingPathComponent("b-retro.md"), atomically: true, encoding: .utf8)
        try? "# No front matter\n- item".write(
            to: root.appendingPathComponent("c-broken.md"), atomically: true, encoding: .utf8
        )
        try? "not markdown".write(to: root.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)

        let all = PlaybookLibrary(userRoot: root).all()
        if all.count != 8 { return "count \(all.count), want 6 built-ins + retro + broken" }
        guard let index = all.firstIndex(where: { $0.id == "design-review" }) else { return "override missing" }
        if index != 1 { return "override moved position: \(index)" }
        if all[index].title != "Our design review" { return "override title \(all[index].title)" }
        if all[index].moves != [.answer, .clarify, .risk] { return "override moves \(all[index].moves)" }
        guard let retro = all.first(where: { $0.id == "retro" }) else { return "extra missing" }
        if retro.title != "Retro" { return "extra title \(retro.title)" }
        guard let broken = all.first(where: { $0.id == "c-broken" }) else { return "broken fallback missing" }
        if broken.moves != MoveID.allCases { return "broken should be generic" }
        if broken.defaultMove != .answer { return "broken default \(broken.defaultMove)" }
        if broken.template != "# No front matter\n- item" { return "broken template \(broken.template)" }
        return nil
    }

    private static func slugCheck() -> String? {
        if PlaybookParser.slug("Design Review") != "design-review" { return "spaces" }
        if PlaybookParser.slug("  My 1:1 Notes ") != "my-1-1-notes" { return "punctuation \(PlaybookParser.slug("  My 1:1 Notes "))" }
        if PlaybookParser.slug("---") != "" { return "dashes only" }
        return nil
    }
}
