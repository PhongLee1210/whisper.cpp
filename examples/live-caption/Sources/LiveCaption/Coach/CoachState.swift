import Foundation
import Observation

enum CoachPhase: Equatable {
    case hidden
    /// Nothing to read yet (no transcript from the others).
    case empty
    /// Rules card shown; `refining` while the on-device model runs.
    case ready(CoachCard, refining: Bool)
}

/// Runs the coach pipeline on demand (hotkey) over the live transcript.
@MainActor
@Observable
final class CoachState {
    private(set) var phase: CoachPhase = .hidden
    /// Why the on-device model is not used, if it isn't.
    private(set) var modelNote: String?

    var isVisible: Bool { phase != .hidden }

    @ObservationIgnored private let transcript: TranscriptStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let modelFactory: () -> Result<CoachModel, CoachUnavailable>

    init(transcript: TranscriptStore, modelFactory: @escaping () -> Result<CoachModel, CoachUnavailable> = OnDeviceCoach.make) {
        self.transcript = transcript
        self.modelFactory = modelFactory
    }

    /// Hotkey: show a fresh card; pressed again while shown, hide it.
    func toggle() {
        if isVisible { hide() } else { refresh() }
    }

    func hide() {
        task?.cancel()
        task = nil
        phase = .hidden
    }

    /// Rebuilds the card from the transcript as it is now.
    func refresh() {
        task?.cancel()
        let context = CoachContext.build(Self.utterances(from: transcript))
        guard !context.isEmpty else {
            phase = .empty
            return
        }
        let rules = CoachPipeline.rulesCard(context)

        let model: CoachModel
        switch modelFactory() {
        case let .success(found):
            model = found
            modelNote = nil
        case let .failure(reason):
            modelNote = reason.text
            phase = .ready(rules, refining: false)
            return
        }

        phase = .ready(rules, refining: true)
        task = Task { [weak self] in
            let card = await CoachPipeline.modelCard(context, model: model)
            guard !Task.isCancelled, let self else { return }
            self.phase = .ready(card, refining: false)
        }
    }

    /// Final turns plus unfinished live text, as the coach reads them.
    static func utterances(from transcript: TranscriptStore) -> [CoachUtterance] {
        func name(_ id: ParticipantID) -> String {
            id == ParticipantIDs.you ? "Me" : (transcript.participant(id)?.displayName ?? id)
        }
        var result = transcript.turns.map { turn in
            CoachUtterance(
                speaker: name(turn.speakerId),
                isMe: turn.speakerId == ParticipantIDs.you,
                start: turn.startTime,
                end: turn.endTime,
                text: turn.finalText
            )
        }
        for segment in transcript.live.values {
            result.append(
                CoachUtterance(
                    speaker: name(segment.speakerId),
                    isMe: segment.speakerId == ParticipantIDs.you,
                    start: segment.startTime,
                    end: segment.startTime,
                    text: segment.text
                )
            )
        }
        return result
    }
}
