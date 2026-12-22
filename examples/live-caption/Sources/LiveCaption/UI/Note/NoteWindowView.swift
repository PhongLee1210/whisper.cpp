import SwiftUI

/// The meeting note window: a playbook picker, "Insert template", the note
/// text and Clear. All note state lives in `NoteStore` (this window edits the
/// same draft the coach reads); the view keeps only the confirm dialog, in an
/// ObservableObject because @State macros are unavailable without Xcode.
///
/// The picker writes the `playbook:` first line of the note — one source of
/// truth for which playbook the coach uses.
struct NoteWindowView: View {
    var notes: NoteStore
    let playbooks: [Playbook]
    @StateObject private var ui = NoteWindowUIState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Divider()
            TextEditor(text: noteText)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(minWidth: 500, minHeight: 540)
        .confirmationDialog(
            "Replace the note with the template?",
            isPresented: $ui.confirmingTemplate,
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) { insertTemplate() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current note text is replaced by the \(selectedPlaybook?.title ?? "playbook") template.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("Playbook", selection: playbookSelection) {
                ForEach(playbooks) { playbook in
                    Text(playbook.title).tag(playbook.id)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 220)
            .help("The note's first line (playbook: …) decides the coach's moves")

            Button {
                if notes.isBlank {
                    insertTemplate()
                } else {
                    ui.confirmingTemplate = true
                }
            } label: {
                Label("Insert template", systemImage: "square.on.square")
            }
            .buttonStyle(.bordered)
            .disabled(selectedPlaybook?.template.isEmpty != false)

            Spacer(minLength: 8)

            Button(role: .destructive) {
                notes.clear()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .help("Empty the note; the draft file is removed")
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(notes.isBlank
                ? "Saved automatically. Your own playbooks: ~/Documents/Meetings/Playbooks/*.md"
                : "Saved automatically. \(caption) · the coach reads this note (⌃⌥K)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    /// "Design review · 4 items"
    private var caption: String {
        let note = notes.parsed
        let title = playbooks.first { $0.id == note.playbookID }?.title ?? "No playbook"
        return "\(title) · \(note.items.count) items"
    }

    /// Edits go through `update` so saves are debounced.
    private var noteText: Binding<String> {
        Binding(
            get: { notes.text },
            set: { notes.update($0) }
        )
    }

    private var playbookSelection: Binding<String> {
        Binding(
            get: { notes.parsed.playbookID ?? playbooks.first?.id ?? "" },
            set: { notes.update(NoteWindowView.setHeader(notes.text, playbookID: $0)) }
        )
    }

    private var selectedPlaybook: Playbook? {
        playbooks.first { $0.id == (notes.parsed.playbookID ?? playbooks.first?.id) }
    }

    private func insertTemplate() {
        guard let playbook = selectedPlaybook else { return }
        notes.update(playbook.template)
    }

    /// Ephemeral view state (the confirm dialog); no Xcode macros needed.
    final class NoteWindowUIState: ObservableObject {
        @Published var confirmingTemplate = false
    }

    /// Replaces the note's `playbook:` first line, or prepends one when there
    /// is none.
    static func setHeader(_ text: String, playbookID: String) -> String {
        let line = "playbook: \(playbookID)"
        var lines = text.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.lowercased().hasPrefix("playbook:") {
                lines[index] = line
                return lines.joined(separator: "\n")
            }
            break
        }
        var insertAt = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? lines.count
        if insertAt > 0, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        lines.insert(line, at: insertAt)
        return lines.joined(separator: "\n")
    }
}
