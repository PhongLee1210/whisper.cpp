import Foundation

/// Checks for the meeting note layer: parsing (playbook line, items, kinds,
/// stable ids) and the note store's draft/attach/clear behavior on disk.
@MainActor
enum NoteSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("note parse: playbook line, items and kinds", parseCheck()),
            ("note ids: stable after whitespace edits, different after word edits", idCheck()),
            ("note items: risks sorted first", orderCheck()),
            ("note store: draft save, attach, sync and clear", storeCheck()),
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
            .appendingPathComponent("NoteSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static let sample = """
    playbook: design-review
    # Goals
    - Ship the new cache by Friday
    - Keep the API stable for mobile
    # My status
    - Cache layer is written, tests are missing
    # Risks
    - Warm-up time doubles first requests
    # Questions to ask
    - Who owns the migration script?
    # Feedback
    - thank them for the review docs
    """

    private static func parseCheck() -> String? {
        let note = NoteParser.parse(sample)
        if note.playbookID != "design-review" { return "playbook \(String(describing: note.playbookID))" }
        if note.items.count != 6 { return "items \(note.items.count)" }
        if note.items.map(\.kind) != [.goal, .goal, .status, .risk, .question, .other] {
            return "kinds \(note.items.map(\.kind))"
        }
        if note.items[3].text != "Warm-up time doubles first requests" { return "risk text \(note.items[3].text)" }
        if note.items[3].section != "Risks" { return "section \(note.items[3].section)" }

        let withoutPlaybook = NoteParser.parse("# Goals\n- one")
        if withoutPlaybook.playbookID != nil { return "no playbook line should be nil" }
        let playbookNotFirst = NoteParser.parse("# Goals\nplaybook: x\n- one")
        if playbookNotFirst.playbookID != nil { return "playbook line only counts as the first line" }
        let emptyBullets = NoteParser.parse("# Goals\n-\n-\n")
        if !emptyBullets.items.isEmpty { return "empty bullets should be skipped" }
        return nil
    }

    private static func idCheck() -> String? {
        let a = NoteParser.stableID("Warm-up time doubles first requests")
        let b = NoteParser.stableID("warm-up   TIME doubles\nfirst requests")
        let c = NoteParser.stableID("Warm-up time doubles second requests")
        if a != b { return "whitespace edit changed the id" }
        if a == c { return "word edit kept the id" }
        if a.isEmpty || a.count != 16 { return "id format \(a)" }
        return nil
    }

    private static func orderCheck() -> String? {
        let note = NoteParser.parse(sample)
        let ordered = note.items.risksFirst()
        if ordered.first?.kind != .risk { return "first \(String(describing: ordered.first?.kind))" }
        if ordered[1].kind != .question { return "second \(ordered[1].kind)" }
        if ordered.count != 6 { return "count \(ordered.count)" }
        return nil
    }

    private static func storeCheck() -> String? {
        let root = makeRoot()
        let store = NoteStore(root: root, text: "")
        if !store.isBlank { return "starts blank" }
        if store.parsed.playbookID != nil { return "blank note has a playbook" }

        store.update("playbook: incident\n# Risks\n- DB failover is untested")
        if store.parsed.items.count != 1 { return "parsed after update \(store.parsed.items.count)" }
        store.flush()
        let draft = try? String(contentsOf: store.draftURL, encoding: .utf8)
        if draft != "playbook: incident\n# Risks\n- DB failover is untested" { return "draft \(String(describing: draft))" }

        let meeting = makeRoot()
        store.attach(to: meeting)
        let note = try? String(contentsOf: meeting.appendingPathComponent(NoteStore.noteFileName), encoding: .utf8)
        if note != store.text { return "note.md \(String(describing: note))" }

        store.update("playbook: incident\n# Risks\n- DB failover is untested\n- Cache eviction too slow")
        store.flush()
        let synced = try? String(contentsOf: meeting.appendingPathComponent(NoteStore.noteFileName), encoding: .utf8)
        if synced != store.text { return "note.md did not sync" }

        store.detach()
        store.clear()
        if !store.isBlank { return "clear left text" }
        if FileManager.default.fileExists(atPath: store.draftURL.path) { return "clear left the draft file" }
        let kept = try? String(contentsOf: meeting.appendingPathComponent(NoteStore.noteFileName), encoding: .utf8)
        if kept == nil || kept?.isEmpty == true { return "note.md should survive a clear" }

        let reload = NoteStore(root: root, text: "")
        if !reload.isBlank { return "reload after clear should be blank" }
        return nil
    }
}
