import Foundation
import Observation

/// The one current meeting note. Before the meeting it is a draft saved
/// (debounced) to `<root>/note-draft.md`; when captions start, `attach(to:)`
/// also writes it into the meeting folder as `note.md`, and later edits keep
/// both in sync until `detach()`. The draft survives the meeting so recurring
/// meetings reuse it; `clear()` empties it.
@MainActor
@Observable
final class NoteStore {
    static let draftFileName = "note-draft.md"
    /// File name of the note inside a meeting folder; read by the recap.
    nonisolated static let noteFileName = "note.md"
    static let saveDelay: Duration = .milliseconds(500)

    /// Where the draft lives (and meetings live under it); injected for tests.
    private let root: URL
    private let fileManager: FileManager

    private(set) var text: String
    /// Meeting folder the note is attached to, nil outside a meeting.
    private(set) var attachedFolder: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(
        root: URL = MeetingStorage.defaultRoot,
        fileManager: FileManager = .default,
        text: String = ""
    ) {
        self.root = root
        self.fileManager = fileManager
        let draft = root.appendingPathComponent(Self.draftFileName)
        if text.isEmpty, let saved = try? String(contentsOf: draft, encoding: .utf8) {
            self.text = saved
        } else {
            self.text = text
        }
    }

    var draftURL: URL { root.appendingPathComponent(Self.draftFileName) }
    var noteURL: URL? { attachedFolder?.appendingPathComponent(Self.noteFileName) }

    var parsed: ParsedNote { NoteParser.parse(text) }
    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Edits the draft text and schedules the debounced save.
    func update(_ newText: String) {
        guard newText != text else { return }
        text = newText
        scheduleSave()
    }

    /// Empties the note. The draft file is removed so the note window starts
    /// blank next time; `note.md` in an attached meeting folder is kept.
    func clear() {
        saveTask?.cancel()
        saveTask = nil
        text = ""
        try? fileManager.removeItem(at: draftURL)
        saveAttachedNote()
    }

    /// Copies the note into the meeting folder as `note.md` and keeps it in
    /// sync with later edits. Called when captions start.
    func attach(to folder: URL) {
        attachedFolder = folder
        flush()
    }

    /// Stops syncing to a meeting folder (the note stays as the draft).
    func detach() {
        attachedFolder = nil
    }

    /// Writes the draft (and `note.md` when attached) now; also called by the
    /// debounced task.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        do {
            if isBlank {
                try? fileManager.removeItem(at: draftURL)
            } else {
                try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
                try text.write(to: draftURL, atomically: true, encoding: .utf8)
            }
        } catch {
            Log.coach.error("note draft save failed: \(String(describing: error), privacy: .public)")
        }
        saveAttachedNote()
    }

    private func saveAttachedNote() {
        guard let folder = attachedFolder else { return }
        do {
            try text.write(to: folder.appendingPathComponent(Self.noteFileName), atomically: true, encoding: .utf8)
        } catch {
            Log.coach.error("note.md save failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
