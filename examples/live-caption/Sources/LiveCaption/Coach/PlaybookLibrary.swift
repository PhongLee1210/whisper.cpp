import Foundation

/// Built-in playbooks merged with the user's own Markdown files in
/// `~/Documents/Meetings/Playbooks/`. A user file with the same id replaces
/// the built-in in place; a file without front matter becomes a generic
/// playbook that keeps its file name as the id. The root is injectable so
/// tests can use a throwaway folder.
struct PlaybookLibrary {
    /// Where user playbook files live.
    let userRoot: URL

    init(userRoot: URL = PlaybookLibrary.defaultUserRoot) {
        self.userRoot = userRoot
    }

    static var defaultUserRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meetings", isDirectory: true)
            .appendingPathComponent("Playbooks", isDirectory: true)
    }

    static let builtIns: [Playbook] = [
        PlaybookParser.parse(PlaybookTexts.standup)!,
        PlaybookParser.parse(PlaybookTexts.designReview)!,
        PlaybookParser.parse(PlaybookTexts.oneOnOne)!,
        PlaybookParser.parse(PlaybookTexts.incident)!,
        PlaybookParser.parse(PlaybookTexts.planning)!,
        PlaybookParser.parse(PlaybookTexts.interview)!,
    ]

    /// Built-ins with user overrides applied in place, then the user's extra
    /// playbooks in file-name order.
    func all() -> [Playbook] {
        var merged: [String: Playbook] = [:]
        var order: [String] = []
        for playbook in Self.builtIns where merged[playbook.id] == nil {
            merged[playbook.id] = playbook
            order.append(playbook.id)
        }
        for playbook in userPlaybooks() {
            if merged[playbook.id] == nil { order.append(playbook.id) }
            merged[playbook.id] = playbook
        }
        return order.compactMap { merged[$0] }
    }

    /// The playbook with this id, built-in or user; nil when no note or file
    /// names it.
    func playbook(id: String) -> Playbook? {
        let wanted = PlaybookParser.slug(id)
        return all().first { $0.id == wanted }
    }

    /// Parsed `.md` files in `userRoot`, sorted by file name. A file that
    /// fails to parse falls back to a generic playbook named after the file.
    private func userPlaybooks() -> [Playbook] {
        let files = (try? FileManager.default.contentsOfDirectory(at: userRoot, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                let name = url.deletingPathExtension().lastPathComponent
                return PlaybookParser.parse(text) ?? PlaybookParser.generic(id: name, template: text)
            }
    }
}
