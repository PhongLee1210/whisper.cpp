import Darwin
import Foundation

/// `--coach-file <transcript.txt> [--rules]`: runs the coach on a text transcript and
/// prints the card. One line per utterance, `Name: text`; `Me:` or `You:` lines are the
/// user. `--rules` skips the on-device model.
enum CoachCLI {
    static func run(path: String) -> Never {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            FileHandle.standardError.write(Data("error: cannot read \(path)\n".utf8))
            exit(1)
        }
        let context = CoachContext.build(parse(text))
        guard !context.isEmpty else {
            print("(nothing from the others to coach on)")
            exit(0)
        }

        let rulesOnly = CommandLine.arguments.contains("--rules")
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let card: CoachCard
            if rulesOnly {
                card = CoachPipeline.rulesCard(context)
            } else {
                switch OnDeviceCoach.make() {
                case let .success(model):
                    let started = Date()
                    card = await CoachPipeline.modelCard(context, model: model)
                    print(String(format: "(model took %.1f s)", Date().timeIntervalSince(started)))
                case let .failure(reason):
                    print("(on-device model unavailable: \(reason.text); using rules)")
                    card = CoachPipeline.rulesCard(context)
                }
            }
            print(render(card))
            fflush(stdout)
            exit(0)
        }
        semaphore.wait()
        exit(0)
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
        lines.append("question: \(card.analysis.question ?? "none")")
        lines.append("key points:")
        lines += card.analysis.keyPoints.map { "  • \($0)" }
        if !card.analysis.options.isEmpty {
            lines.append("options:")
            lines += card.analysis.options.map { "  ◦ \($0)" }
        }
        lines.append("outline: \(card.analysis.shape.title)")
        for (index, step) in card.outline.enumerated() {
            lines.append("  \(index + 1). \(step.label) — \(step.hint)")
            lines += step.stems.map { "       \($0)" }
        }
        lines.append(card.rephraseIsRestate ? "restate the question:" : "say it again:")
        lines += card.rephrase.map { "  \($0)" }
        return lines.joined(separator: "\n")
    }
}
