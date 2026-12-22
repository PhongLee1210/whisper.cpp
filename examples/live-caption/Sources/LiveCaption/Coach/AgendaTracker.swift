import Foundation
import Observation

/// State of one note item in the agenda.
enum AgendaItemState: String, Codable, Sendable, Equatable {
    /// Not raised yet.
    case open
    /// Your own speech covered the item (auto-detected).
    case likelyRaised = "likely-raised"
    /// You marked it raised (manual).
    case raised
    /// You undid an auto "likely raised" (manual).
    case unraised

    var isRaised: Bool { self == .raised || self == .likelyRaised }
}

/// Per-item agenda record as persisted in `agenda.json`.
struct AgendaItemRecord: Codable, Equatable, Sendable {
    var id: String
    var text: String
    var kind: String
    var state: AgendaItemState
    /// Set once the user toggled the item; auto-marking stops for it.
    var manual: Bool
    /// Seconds since the meeting start, when it was raised.
    var raisedAt: Double?
}

/// `agenda.json` contents.
struct AgendaRecord: Codable, Equatable, Sendable {
    var schema: Int = 1
    var items: [AgendaItemRecord] = []
}

/// Tracks which note items were raised during the meeting. Items are marked
/// "likely raised" when your own speech covers at least half of their content
/// words within a 30 s window of your talking; a manual toggle always wins
/// over later auto-marking. Saved to `<meeting>/agenda.json`.
@MainActor
@Observable
final class AgendaTracker {
    /// File name inside a meeting folder; read by the recap after the meeting.
    nonisolated static let fileName = "agenda.json"

    /// Meeting folder where `agenda.json` is written; nil outside a meeting.
    private(set) var folder: URL?
    private(set) var records: [AgendaItemRecord] = []
    /// Host-clock value that maps to "0 seconds into the meeting".
    private var sessionStart: HostSeconds?
    @ObservationIgnored private var dirty = false

    /// Your speech in this window counts as covering an item.
    static let speechWindow: Double = 30
    /// Fraction of an item's content words that must appear in your speech.
    static let coverage: Double = 0.5
    /// Minimum shared content words before an item can be auto-marked.
    static let minSharedWords = 2

    /// Rebuilds the agenda from the note at captions start. Fresh meeting,
    /// fresh marks.
    func reset(items: [NoteItem], sessionStart: HostSeconds?) {
        self.sessionStart = sessionStart
        records = items.map { item in
            AgendaItemRecord(
                id: item.id,
                text: item.text,
                kind: item.kind.rawValue,
                state: .open,
                manual: false,
                raisedAt: nil
            )
        }
        dirty = true
        save()
    }

    /// Points the tracker at the meeting folder; nothing is loaded (a fresh
    /// meeting's agenda starts empty) but later saves write here.
    func attach(to folder: URL) {
        self.folder = folder
        save()
    }

    func detach() {
        folder = nil
    }

    /// Note items that are not raised, in the given order.
    func openItems(in items: [NoteItem]) -> [NoteItem] {
        let raised = Set(records.filter(\.state.isRaised).map(\.id))
        return items.filter { !raised.contains($0.id) }
    }

    /// Items for the card's strip: everything not manually raised, so open,
    /// undone and auto-marked ("likely raised") items all show; a click on a
    /// likely-raised item undoes the auto mark.
    func stripItems(in items: [NoteItem]) -> [NoteItem] {
        let raised = Set(records.filter { $0.state == .raised }.map(\.id))
        return items.filter { !raised.contains($0.id) }
    }

    /// The item's current state (open when unknown).
    func state(of id: String) -> AgendaItemState {
        records.first { $0.id == id }?.state ?? .open
    }

    /// Click on the card's open-items strip: open → raised, raised → open, and
    /// one click on an auto "likely raised" undoes the mark (unraised). Always
    /// manual, so later auto-marking leaves the item alone.
    func toggle(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        switch records[index].state {
        case .open, .unraised:
            records[index].state = .raised
            if records[index].raisedAt == nil {
                records[index].raisedAt = now()
            }
        case .raised:
            records[index].state = .open
            records[index].raisedAt = nil
        case .likelyRaised:
            records[index].state = .unraised
            records[index].raisedAt = nil
        }
        records[index].manual = true
        dirty = true
        save()
    }

    /// Auto-marks open, not-yet-manual items whose content words are covered
    /// by your own utterances. Manual marks always win.
    func autoMark(myUtterances: [CoachUtterance], items: [NoteItem]) {
        let mine = myUtterances
            .filter(\.isMe)
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.start < $1.start }
        guard !mine.isEmpty else { return }

        var changed = false
        for (index, record) in records.enumerated() {
            guard record.state == .open, !record.manual else { continue }
            guard let item = items.first(where: { $0.id == record.id }) else { continue }
            let itemWords = Set(Guard.contentWords(item.text))
            guard itemWords.count > 0 else { continue }

            for utterance in mine {
                let window = mine.filter { abs($0.start - utterance.start) <= Self.speechWindow }
                let spoken = Set(window.flatMap { Guard.contentWords($0.text) })
                let shared = itemWords.intersection(spoken)
                let covered = Double(shared.count) / Double(itemWords.count) >= Self.coverage
                if covered, shared.count >= Self.minSharedWords {
                    records[index].state = .likelyRaised
                    records[index].raisedAt = max(0, utterance.start - (sessionStart ?? utterance.start))
                    changed = true
                    break
                }
            }
        }
        if changed {
            dirty = true
            save()
        }
    }

    /// Writes `agenda.json` when there are unsaved changes. Recurring meetings
    /// keep their agenda until `reset`.
    func save() {
        guard let folder, dirty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(AgendaRecord(items: records))
            try data.write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
            dirty = false
        } catch {
            Log.coach.error("agenda save failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Reads `agenda.json` from a folder, nil when there is none. Used by the
    /// recap after the meeting; pure file IO, safe off the main actor.
    nonisolated static func load(from folder: URL) -> AgendaRecord? {
        let url = folder.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AgendaRecord.self, from: data)
    }

    private func now() -> Double {
        guard let sessionStart else { return 0 }
        return max(0, HostClock.now() - sessionStart)
    }
}
