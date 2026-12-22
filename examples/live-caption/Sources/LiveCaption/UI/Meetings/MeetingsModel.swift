import AppKit
import Observation

/// Data model of the Meetings window: the saved-meeting list grouped by day
/// (minus the live recording), the selected meeting's loaded transcript, and
/// the actions on it (rename, keep, export, delete). No views and no capture
/// here: the live transcript lives in `CaptionStore`; this model only ever
/// holds one saved transcript in memory, for the current selection.
@MainActor
@Observable
final class MeetingsModel {
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let meetings: [MeetingMeta]
    }

    let library: MeetingLibrary

    /// Returns the id of the meeting being recorded right now, if any.
    /// Injected so tests don't need a CaptionStore.
    @ObservationIgnored let currentMeetingId: () -> String?

    /// The diarization queue driving speaker separation; nil when the model
    /// runs without one (tests).
    let diarization: DiarizationQueue?

    /// View state for the detail transcript (filter/search), separate from the
    /// live overlay's.
    let ui: OverlayUIState

    private(set) var selectedId: String?
    private(set) var selectedMeta: MeetingMeta?
    /// Loaded only for the selected saved meeting; nil otherwise (only one
    /// transcript in memory).
    private(set) var transcript: TranscriptStore?
    private(set) var lines: [MeetingLine] = []
    /// Participants implied by the selected meeting's `speakers.json`; nil
    /// when it has none (then `meta.participants` is used as saved).
    private(set) var speakerParticipants: [ParticipantSnapshot]?
    var titleDraft = ""
    var confirmingDelete = false
    private(set) var errorMessage: String?

    // Recap state: built on demand, shown below the meeting header.
    private(set) var recap: String?
    private(set) var recapRunning = false
    private(set) var recapProgress: String?
    private(set) var recapError: String?
    @ObservationIgnored private var recapTask: Task<Void, Never>?

    init(
        library: MeetingLibrary,
        currentMeetingId: @escaping () -> String?,
        defaults: UserDefaults = .standard,
        diarization: DiarizationQueue? = nil
    ) {
        self.library = library
        self.currentMeetingId = currentMeetingId
        self.diarization = diarization
        self.ui = OverlayUIState(defaults: defaults)
    }

    /// Rescans the library; if the selected meeting no longer exists, clears
    /// the selection.
    func refresh() {
        library.scan()
        // The recording that was selected has ended: show it as a saved meeting.
        if let id = selectedId, selectedMeta == nil, id != currentMeetingId(),
           library.meetings.contains(where: { $0.id == id }) {
            select(id)
            return
        }
        guard let id = selectedId,
              id != currentMeetingId(),
              !library.meetings.contains(where: { $0.id == id })
        else { return }
        select(nil)
    }

    /// Saved meetings minus the current recording, grouped "Today" / "Yesterday" /
    /// "Earlier" by `startedAt` in `calendar` relative to `now`; empty sections are
    /// omitted and the newest-first order of `library.meetings` is kept.
    func sections(now: Date, calendar: Calendar = .current) -> [Section] {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        var todayMeetings: [MeetingMeta] = []
        var yesterdayMeetings: [MeetingMeta] = []
        var earlierMeetings: [MeetingMeta] = []
        for meta in library.meetings where meta.id != currentMeetingId() {
            if calendar.isDate(meta.startedAt, inSameDayAs: now) {
                todayMeetings.append(meta)
            } else if calendar.isDate(meta.startedAt, inSameDayAs: yesterday) {
                yesterdayMeetings.append(meta)
            } else {
                earlierMeetings.append(meta)
            }
        }

        var result: [Section] = []
        if !todayMeetings.isEmpty {
            result.append(Section(id: "today", title: "Today", meetings: todayMeetings))
        }
        if !yesterdayMeetings.isEmpty {
            result.append(Section(id: "yesterday", title: "Yesterday", meetings: yesterdayMeetings))
        }
        if !earlierMeetings.isEmpty {
            result.append(Section(id: "earlier", title: "Earlier", meetings: earlierMeetings))
        }
        return result
    }

    /// Selects a saved meeting: loads its lines into a fresh `TranscriptStore`
    /// (`store.load(meta:lines:)`), sets `titleDraft` to its title and resets
    /// `ui`. Passing nil or the current recording's id clears
    /// `transcript`/`lines`/`selectedMeta` while `selectedId` keeps the id (the
    /// view shows the live transcript for the current id itself).
    func select(_ id: String?) {
        guard let id,
              id != currentMeetingId(),
              let meta = library.meetings.first(where: { $0.id == id })
        else {
            selectedId = id
            clearSelectedMeeting()
            return
        }

        selectedId = meta.id
        selectedMeta = meta
        let loaded = library.load(id: meta.id)
        lines = loaded.lines
        speakerParticipants = loaded.participants
        let store = TranscriptStore()
        store.load(meta: effectiveMeta(meta), lines: lines)
        transcript = store
        titleDraft = meta.title
        confirmingDelete = false
        errorMessage = nil
        loadRecap()
        ui.reset()
    }

    /// Shows the meeting's existing recap.md, if it was ever written.
    private func loadRecap() {
        recapError = nil
        recapProgress = nil
        guard let meta = selectedMeta else {
            recap = nil
            return
        }
        let url = library.folder(for: meta.id).appendingPathComponent("recap.md")
        recap = (try? String(contentsOf: url, encoding: .utf8)) ?? nil
    }

    /// Builds the recap for the selected meeting and overwrites its
    /// recap.md. Progress per chunk; a model error leaves the rules' part.
    func runRecap() {
        guard let meta = selectedMeta, !recapRunning else { return }
        recapTask?.cancel()
        let folder = library.folder(for: meta.id)
        recapRunning = true
        recapError = nil
        recapProgress = nil
        recap = nil
        recapTask = Task { [weak self] in
            let model: CoachModel?
            switch OnDeviceCoach.make() {
            case let .success(found):
                model = found
            case let .failure(reason):
                model = nil
                self?.recapError = "recap: \(reason.text) — rules only"
            }
            if let text = await Recapper.recap(folder: folder, model: model, progress: { [weak self] current, total in
                Task { @MainActor [weak self] in
                    self?.recapProgress = "chunk \(current) of \(total)"
                }
            }) {
                do {
                    try Recapper.write(text, to: folder)
                    self?.recap = text
                    self?.recapError = nil
                } catch {
                    self?.recapError = error.localizedDescription
                }
            } else {
                self?.recapError = "no transcript to recap in \"\(meta.title)\""
            }
            self?.recapProgress = nil
            self?.recapRunning = false
        }
    }

    /// Commits the title draft. The trimmed draft becomes the meeting's title
    /// with `kept = true` and is saved; an empty draft restores `titleDraft`
    /// to the old title and does nothing. Errors land in `errorMessage`.
    func commitTitle() {
        guard var meta = selectedMeta else { return }
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            titleDraft = meta.title
            return
        }
        meta.title = trimmed
        meta.kept = true
        do {
            try library.save(meta)
            selectedMeta = meta
            titleDraft = trimmed
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Marks the selected meeting `kept = true` and saves it.
    func keep() {
        guard var meta = selectedMeta else { return }
        meta.kept = true
        do {
            try library.save(meta)
            selectedMeta = meta
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Markdown export of the selected meeting, nil when none is selected.
    func markdown() -> String? {
        guard let meta = selectedMeta else { return nil }
        return MeetingMarkdown.render(meta: effectiveMeta(meta), lines: lines)
    }

    /// The meta as displayed: with the relabelled participants when the
    /// meeting was diarized, otherwise as saved.
    private func effectiveMeta(_ meta: MeetingMeta) -> MeetingMeta {
        var effective = meta
        if let participants = speakerParticipants {
            effective.participants = participants
        }
        return effective
    }

    /// The selected meeting's participants as displayed (relabelled when
    /// diarized).
    var effectiveParticipants: [ParticipantSnapshot] {
        guard let meta = selectedMeta else { return [] }
        return speakerParticipants ?? meta.participants
    }

    // MARK: - Speaker separation

    /// Sidebar suffix after the duration while separation is queued or
    /// running (with its percentage once known), or a warning mark when it
    /// failed; nil when there is nothing to show.
    func diarizationSuffix(_ meta: MeetingMeta) -> String? {
        switch meta.diarization {
        case .pending:
            return " · Separating speakers…"
        case .running:
            if let job = diarization?.progress[meta.id], job.total > 0 {
                let percent = Int(Double(job.done) / Double(job.total) * 100)
                return " · Separating speakers… \(percent)%"
            }
            return " · Separating speakers…"
        case .failed:
            return " · ⚠︎"
        case .done, .noAudio, nil:
            return nil
        }
    }

    /// Detail banner for the selected meeting's separation state; nil when
    /// there is nothing to show.
    struct DiarizationBanner: Equatable {
        var text: String
        var showRetry: Bool
    }

    /// Detail banner for a meeting's separation state; nil when there is
    /// nothing to show.
    func diarizationBanner(for meta: MeetingMeta?) -> DiarizationBanner? {
        guard let meta else { return nil }
        switch meta.diarization {
        case .pending, .running:
            return DiarizationBanner(text: "Separating speakers. Labels update when done.", showRetry: false)
        case .failed:
            return DiarizationBanner(text: "Couldn't separate speakers", showRetry: true)
        case .done, .noAudio, nil:
            return nil
        }
    }

    var diarizationBanner: DiarizationBanner? {
        diarizationBanner(for: selectedMeta)
    }

    /// True when the selected meeting can be separated again: it has saved
    /// audio and no separation job is running or waiting.
    var canSeparateSpeakers: Bool {
        guard let meta = selectedMeta, let diarization, !diarization.isWorking else { return false }
        return FileManager.default.fileExists(
            atPath: MeetingAudioRecorder.url(for: .them, in: library.folder(for: meta.id)).path)
    }

    /// Runs speaker separation again on the selected meeting: drops its
    /// `speakers.json` and enqueues. No-op without a queue or saved audio.
    func separateSpeakersAgain() {
        guard let id = selectedId, let diarization else { return }
        let folder = library.folder(for: id)
        guard FileManager.default.fileExists(
            atPath: MeetingAudioRecorder.url(for: .them, in: folder).path)
        else { return }
        try? FileManager.default.removeItem(at: MeetingStorage.speakersURL(in: folder))
        diarization.enqueue(id: id)
        refresh()
    }

    /// Called when a meeting finished diarizing: refresh the list, and
    /// reload the selection so its lines relabel immediately.
    func diarizationDidChange(id: String) {
        refresh()
        if selectedId == id, selectedMeta != nil {
            select(id)
        }
    }

    /// Puts `markdown()` on `NSPasteboard.general` as `.string`.
    func copyMarkdown() {
        guard let text = markdown() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Reveals the selected meeting's folder in Finder.
    func revealInFinder() {
        guard let id = selectedId else { return }
        NSWorkspace.shared.activateFileViewerSelecting([library.folder(for: id)])
    }

    /// Deletes the selected meeting (never the current recording), then clears
    /// the selection. Errors land in `errorMessage`.
    func deleteSelected() {
        guard let id = selectedId, id != currentMeetingId() else { return }
        do {
            try library.delete(id: id)
            errorMessage = nil
            select(nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// "47 min" / "1 h 5 min" / "<1 min" from `endedAt - startedAt`; a meeting
    /// that never closed reads as "—".
    static func durationLabel(_ meta: MeetingMeta) -> String {
        guard let endedAt = meta.endedAt else { return "—" }
        let minutes = Int(max(0, endedAt.timeIntervalSince(meta.startedAt)) / 60)
        if minutes < 1 { return "<1 min" }
        if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes) min"
    }

    /// "Expires in Nd" for drafts, "Expires today" on the last day; nil for
    /// kept meetings.
    func expiryLabel(_ meta: MeetingMeta, now: Date) -> String? {
        guard let days = library.daysUntilPurge(meta, now: now) else { return nil }
        return days == 0 ? "Expires today" : "Expires in \(days)d"
    }

    /// Drops everything the selection had loaded (not `selectedId`, which the
    /// view compares against `currentMeetingId()`).
    private func clearSelectedMeeting() {
        selectedMeta = nil
        transcript = nil
        lines = []
        speakerParticipants = nil
        titleDraft = ""
        confirmingDelete = false
        errorMessage = nil
        recap = nil
        recapError = nil
        recapProgress = nil
        ui.reset()
    }
}
