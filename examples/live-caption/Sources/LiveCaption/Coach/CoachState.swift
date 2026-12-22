import Foundation
import Observation

enum CoachPhase: Equatable {
    case hidden
    /// Nothing to read yet (no transcript from the others).
    case empty
    /// Rules card shown; `refining` while the on-device model runs.
    case ready(CoachCard, refining: Bool)
}

/// Runs the coach pipeline on demand (hotkey) over the live transcript and
/// the current meeting note. The card is built for the suggested move, or for
/// a move picked on the chip row. While captions run, the user's own turns
/// auto-mark covered note items in the agenda.
@MainActor
@Observable
final class CoachState {
    private(set) var phase: CoachPhase = .hidden
    /// Why the on-device model is not used, if it isn't.
    private(set) var modelNote: String?

    var isVisible: Bool { phase != .hidden }

    /// The move the visible card is built for (nil when hidden or empty).
    var currentMove: MoveID? {
        if case let .ready(card, _) = phase { return card.move }
        return nil
    }

    @ObservationIgnored private let transcript: TranscriptStore
    @ObservationIgnored private let notes: NoteStore
    @ObservationIgnored private let agenda: AgendaTracker
    @ObservationIgnored private let playbooks: PlaybookLibrary
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let modelFactory: () -> Result<CoachModel, CoachUnavailable>

    init(
        transcript: TranscriptStore,
        notes: NoteStore = NoteStore(),
        agenda: AgendaTracker = AgendaTracker(),
        playbooks: PlaybookLibrary = PlaybookLibrary(),
        modelFactory: @escaping () -> Result<CoachModel, CoachUnavailable> = OnDeviceCoach.make
    ) {
        self.transcript = transcript
        self.notes = notes
        self.agenda = agenda
        self.playbooks = playbooks
        self.modelFactory = modelFactory
        observeTranscript()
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

    /// Rebuilds the card from the transcript and note as they are now.
    /// `move` nil means the suggested move; a chip click passes its own.
    func refresh(move requested: MoveID? = nil) {
        task?.cancel()
        let context = CoachContext.build(Self.utterances(from: transcript))
        guard !context.isEmpty else {
            phase = .empty
            return
        }

        let note = notes.parsed
        let playbook = resolvePlaybook(for: note)
        let openItems = agenda.openItems(in: note.items).risksFirst()
        let suggested = MoveSelector.suggest(context: context, openItems: openItems, playbook: playbook)
        let move = requested.flatMap { playbook.moves.contains($0) ? $0 : nil } ?? suggested.move
        let strip = agenda.stripItems(in: note.items).risksFirst().prefix(3).map {
            CardNoteItem(item: $0, likelyRaised: agenda.state(of: $0.id) == .likelyRaised)
        }
        let noteInput = CoachPipeline.NoteInput(parsed: note, openItems: openItems, stripItems: Array(strip))
        let rules = CoachPipeline.rulesCard(
            context, note: noteInput, playbook: playbook, move: move, suggested: suggested
        )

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
            let card = await CoachPipeline.modelCard(
                context, note: noteInput, playbook: playbook, move: move, suggested: suggested, model: model
            )
            guard !Task.isCancelled, let self else { return }
            self.phase = .ready(card, refining: false)
        }
    }

    /// Click on an open item in the card: toggle raised, then rebuild.
    func toggle(item id: String) {
        agenda.toggle(id)
        refresh(move: currentMove)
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

    /// The note's `playbook:` line decides; an unknown id or no line falls
    /// back to the first playbook in the library.
    private func resolvePlaybook(for note: ParsedNote) -> Playbook {
        if let id = note.playbookID, let found = playbooks.playbook(id: id) {
            return found
        }
        return playbooks.all().first ?? PlaybookLibrary.builtIns[0]
    }

    /// Auto-marks note items your own speech covers, whenever a turn is
    /// finalized (so the marks are there even without a hotkey press).
    private func observeTranscript() {
        withObservationTracking {
            _ = transcript.turns
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.autoMarkAgenda()
                self?.observeTranscript()
            }
        }
    }

    private func autoMarkAgenda() {
        guard agenda.folder != nil else { return }
        let note = notes.parsed
        guard !note.items.isEmpty else { return }
        agenda.autoMark(myUtterances: Self.utterances(from: transcript), items: note.items)
    }
}
