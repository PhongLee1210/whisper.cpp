import Darwin
import Foundation

/// `--coach-file <transcript.txt> [--note <md>] [--move <id>] [--rules]`:
/// runs the coach on a text transcript and prints the card. One line per
/// utterance, `Name: text`; `Me:` or `You:` lines are the user. The note is
/// the meeting note markdown (`--note`); without it no note is used. `--move`
/// picks a move instead of the suggested one; `--rules` skips the on-device
/// model.
enum CoachCLI {
    static func run(path: String) -> Never {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            FileHandle.standardError.write(Data("error: cannot read \(path)\n".utf8))
            exit(1)
        }
        let args = CommandLine.arguments
        let noteText = value(after: "--note", in: args).flatMap {
            try? String(contentsOfFile: $0, encoding: .utf8)
        }
        let note = NoteParser.parse(noteText ?? "")
        let library = PlaybookLibrary()
        let playbook = library.playbook(id: note.playbookID ?? "") ?? library.all().first ?? PlaybookLibrary.builtIns[0]

        let context = CoachContext.build(parse(text))
        guard !context.isEmpty else {
            print("(nothing from the others to coach on)")
            exit(0)
        }

        let openItems = note.items.risksFirst()
        let stripItems = openItems.prefix(3).map { CardNoteItem(item: $0, likelyRaised: false) }
        let suggested = MoveSelector.suggest(context: context, openItems: openItems, playbook: playbook)
        let requested = value(after: "--move", in: args).flatMap { MoveID(rawValue: $0.lowercased()) }
        let move = requested.flatMap { playbook.moves.contains($0) ? $0 : nil } ?? suggested.move
        let noteInput = CoachPipeline.NoteInput(parsed: note, openItems: openItems, stripItems: Array(stripItems))

        let rulesOnly = args.contains("--rules")
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let card: CoachCard
            if rulesOnly {
                card = CoachPipeline.rulesCard(
                    context, note: noteInput, playbook: playbook, move: move, suggested: suggested
                )
            } else {
                switch OnDeviceCoach.make() {
                case let .success(model):
                    let started = Date()
                    card = await CoachPipeline.modelCard(
                        context, note: noteInput, playbook: playbook, move: move, suggested: suggested, model: model
                    )
                    print(String(format: "(model took %.1f s)", Date().timeIntervalSince(started)))
                case let .failure(reason):
                    print("(on-device model unavailable: \(reason.text); using rules)")
                    card = CoachPipeline.rulesCard(
                        context, note: noteInput, playbook: playbook, move: move, suggested: suggested
                    )
                }
            }
            print(render(card))
            fflush(stdout)
            exit(0)
        }
        semaphore.wait()
        exit(0)
    }

    /// The argument after `flag`, when present.
    private static func value(after flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

/// `Name: text` lines; the line index stands in for time (10 s per line).
    static func parse(_ text: String) -> [CoachUtterance] {
        text.split(whereSeparator: \.isNewline).enumerated().compactMap { index, raw in
            let line = String(raw)
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let speaker = line[..<colon].trimmingCharacters(in: .whitespaces)
            let words = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !speaker.isEmpty, !words.isEmpty else { return nil }
            let isMe = ["me", "you"].contains(speaker.lowercased())
            let start = Double(index) * 10
            return CoachUtterance(speaker: isMe ? "Me" : speaker, isMe: isMe, start: start, end: start + 9, text: words)
        }
    }

    static func render(_ card: CoachCard) -> String {
        var lines = ["source: \(card.source.rawValue)  covered: \(Int(card.coveredSeconds)) s"]
        if !card.moves.isEmpty {
            lines.append("moves: \(card.moves.map(\.title).joined(separator: ", "))")
            lines.append("move: \(card.move.title)\(card.move == card.suggested ? " (suggested)" : "")")
        }
        if let item = card.item {
            lines.append("item: \(item.kind.noteLabel): \(item.text)")
        }
        lines.append("question: \(card.analysis.question ?? "none")")
        lines.append("key points:")
        lines += card.analysis.keyPoints.map { "  • \($0)" }
        if !card.analysis.options.isEmpty {
            lines.append("options:")
            lines += card.analysis.options.map { "  ◦ \($0)" }
        }
        lines.append("outline: \(card.move == .answer ? card.analysis.shape.title : card.move.title)")
        for (index, step) in card.outline.enumerated() {
            lines.append("  \(index + 1). \(step.label) — \(step.hint)")
            lines += step.stems.map { "       \($0)" }
        }
        lines.append(card.rephraseIsRestate ? "restate the question:" : "say it again:")
        lines += card.rephrase.map { "  \($0)" }
        if !card.openItems.isEmpty {
            lines.append("open items:")
            lines += card.openItems.map { "  ◦ \($0.item.kind.noteLabel): \($0.item.text)\($0.likelyRaised ? " (likely raised)" : "")" }
        }
        return lines.joined(separator: "\n")
    }
}

/// `--recap <meeting folder> [--write] [--rules]`: builds the recap from a
/// saved meeting folder and prints it; `--write` also writes `recap.md` next
/// to the transcript. `--rules` skips the on-device model.
enum RecapCLI {
    static func run(folder: String) -> Never {
        let url = URL(fileURLWithPath: folder)
        let args = CommandLine.arguments
        guard Recapper.load(folder: url) != nil else {
            FileHandle.standardError.write(Data("error: cannot read a meeting at \(folder)\n".utf8))
            exit(1)
        }
        let rulesOnly = args.contains("--rules")
        let write = args.contains("--write")
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let model: CoachModel?
            if rulesOnly {
                model = nil
            } else {
                switch OnDeviceCoach.make() {
                case let .success(found): model = found
                case let .failure(reason):
                    print("(on-device model unavailable: \(reason.text); rules only)")
                    model = nil
                }
            }
            guard let recap = await Recapper.recap(folder: url, model: model, progress: { current, total in
                print("(chunk \(current) of \(total))")
            }) else {
                print("(nothing to recap at \(folder))")
                exit(1)
            }
            print(recap)
            if write {
                do {
                    try Recapper.write(recap, to: url)
                    print("(wrote \(url.path)/recap.md)")
                } catch {
                    FileHandle.standardError.write(Data("error: cannot write recap.md\n".utf8))
                    exit(1)
                }
            }
            fflush(stdout)
            exit(0)
        }
        semaphore.wait()
        exit(0)
    }
}
