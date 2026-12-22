import Foundation
import SwiftUI

/// The Meetings window: saved meetings grouped by day in the sidebar and the
/// selected meeting's transcript in the detail area. While capture runs, the
/// sidebar pins the current recording and selecting it shows the live
/// transcript instead of a saved one. The two columns are factored into
/// `MeetingsSidebar` and `MeetingDetail` so they can be rendered without a
/// `NavigationSplitView` (snapshots).
struct MeetingsView: View {
    @Bindable var model: MeetingsModel
    var store: CaptionStore

    var body: some View {
        NavigationSplitView {
            MeetingsSidebar(model: model, store: store)
        } detail: {
            MeetingDetail(model: model, store: store)
        }
        .frame(minWidth: 720, minHeight: 440)
        .toolbar { meetingsToolbar }
        .confirmationDialog(
            "Delete this meeting?",
            isPresented: $model.confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.deleteSelected() }
        } message: {
            Text("The transcript is removed from disk.")
        }
        .onAppear {
            model.refresh()
            // Also covers the window SwiftUI restores at launch.
            NSApp.activate()
        }
        .onChange(of: store.isRunning) { _, _ in
            // A new recording is pinned; it leaves the saved list.
            model.refresh()
        }
        .onChange(of: store.lastMeeting) { _, _ in
            // Set once Stop has closed the meeting on disk (isRunning flips
            // earlier, at .stopping): the ended recording reappears as a saved
            // meeting, and popover renames/keeps show up here.
            model.refresh()
        }
    }

    /// Actions on the selected saved meeting; every one is disabled while the
    /// live recording, or nothing at all, is selected.
    @ToolbarContentBuilder
    private var meetingsToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                model.keep()
            } label: {
                Label("Keep", systemImage: "star")
            }
            .disabled(model.selectedMeta?.kept ?? true)
            .help(model.selectedMeta?.kept == true ? "Already kept" : "Keep this meeting")

            Button {
                model.copyMarkdown()
            } label: {
                Label("Copy as Markdown", systemImage: "doc.on.doc")
            }
            .disabled(model.selectedMeta == nil)
            .help("Copy the transcript to the clipboard as Markdown")

            Button {
                model.revealInFinder()
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .disabled(model.selectedMeta == nil)
            .help("Show this meeting's folder in Finder")

            Button {
                model.runRecap()
            } label: {
                Label(
                    model.recapRunning ? (model.recapProgress ?? "Recapping…") : "Recap",
                    systemImage: "wand.and.stars"
                )
            }
            .disabled(model.selectedMeta == nil || model.recapRunning)
            .help("Write recap.md next to the transcript: decisions, follow-ups, your promises")

            Button {
                model.separateSpeakersAgain()
            } label: {
                Label("Separate Speakers Again", systemImage: "person.2.wave.2")
            }
            .disabled(!model.canSeparateSpeakers)
            .help("Run speaker separation again on this meeting's saved audio")

            Button {
                model.confirmingDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(model.selectedMeta == nil)
            .help("Delete this meeting")
        }
    }
}

/// The meeting being recorded right now, as the sidebar pins it: nil while
/// capture is stopped.
private extension CaptionStore {
    var currentRecordingMeta: MeetingMeta? {
        guard isRunning else { return nil }
        return recorder.meta
    }
}

/// "HH:mm" start time on a 24-hour clock, like saved-meeting default titles.
private func meetingClock(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
}

/// Sidebar column: the pinned live recording above the saved meetings grouped
/// by day. Selecting a row routes through `MeetingsModel.select(_:)`, which
/// loads the saved transcript (or clears the way for the live one).
struct MeetingsSidebar: View {
    @Bindable var model: MeetingsModel
    var store: CaptionStore

    /// The list selection follows `selectedId` and routes changes through
    /// `select(_:)` instead of writing the property directly.
    private var selection: Binding<String?> {
        Binding(
            get: { model.selectedId },
            set: { model.select($0) }
        )
    }

    var body: some View {
        let sections = model.sections(now: Date())
        List(selection: selection) {
            if let current = store.currentRecordingMeta {
                RecordingRow(meta: current)
                    .tag(current.id)
            }
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.meetings, id: \.id) { meta in
                        MeetingRow(
                            meta: meta,
                            expiry: model.expiryLabel(meta, now: Date()),
                            diarization: model.diarizationSuffix(meta)
                        )
                        .tag(meta.id)
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        .overlay {
            if sections.isEmpty, store.currentRecordingMeta == nil {
                ContentUnavailableView(
                    "No meetings yet",
                    systemImage: "text.bubble",
                    description: Text("Meetings are saved while Live Caption runs.")
                )
            }
        }
    }
}

/// Pinned first row while a meeting is being recorded.
private struct RecordingRow: View {
    let meta: MeetingMeta

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "record.circle")
                .font(.system(size: 13))
                .foregroundStyle(.red)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("Recording…")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(meetingClock(meta.startedAt))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One saved meeting: title, start time and duration, with a star when kept
/// and the draft's expiry otherwise. While speaker separation is queued or
/// running it appends its progress; a failure appends a warning mark.
private struct MeetingRow: View {
    let meta: MeetingMeta
    let expiry: String?
    let diarization: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meta.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                secondaryLine
            }
            Spacer(minLength: 4)
            trailing
        }
        .accessibilityElement(children: .combine)
    }

    private var secondaryLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(meetingClock(meta.startedAt))
            Text(" · \(MeetingsModel.durationLabel(meta))")
            if let diarization {
                Text(diarization)
                    .help(
                        meta.diarization == .failed
                            ? "Couldn't separate speakers"
                            : "Separating speakers"
                    )
            }
            if meta.interrupted {
                Text(" · Interrupted")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var trailing: some View {
        if meta.kept {
            Image(systemName: "star.fill")
                .font(.system(size: 12))
                .foregroundStyle(.yellow)
        } else if let expiry {
            Text(expiry)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

/// Detail column: the live transcript while the recording is selected, the
/// saved meeting's header and transcript otherwise, or a prompt when nothing
/// is selected.
struct MeetingDetail: View {
    @Bindable var model: MeetingsModel
    var store: CaptionStore

    var body: some View {
        if let current = store.currentRecordingMeta, model.selectedId == current.id {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "record.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(.red)
                    Text("Recording…")
                        .font(.title2.weight(.semibold))
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .accessibilityElement(children: .combine)

                transcriptCard(store.transcript, isLive: true)
            }
        } else if let meta = model.selectedMeta {
            VStack(alignment: .leading, spacing: 0) {
                savedHeader(meta)
                if let banner = model.diarizationBanner {
                    diarizationBannerCard(banner)
                }
                if let message = model.recapError {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.Popover.errorText)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                }
                if let recap = model.recap {
                    recapCard(recap)
                }
                if let transcript = model.transcript {
                    transcriptCard(transcript, isLive: false)
                }
            }
        } else {
            ContentUnavailableView("Select a meeting", systemImage: "sidebar.left")
        }
    }

    /// Editable title, the summary line, and any error from the actions on it.
    private func savedHeader(_ meta: MeetingMeta) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Title", text: $model.titleDraft)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .onSubmit { model.commitTitle() }
                .accessibilityLabel("Meeting title")

            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(meta.startedAt.formatted(date: .abbreviated, time: .shortened))
                Text(" · \(MeetingsModel.durationLabel(meta))")
                let names = model.effectiveParticipants.map(\.displayName).joined(separator: ", ")
                if !names.isEmpty {
                    Text(" · \(names)")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let message = model.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.Popover.errorText)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    /// Separation status below the header: a quiet note with a spinner while
    /// the job runs, a warning with Retry after a failure.
    private func diarizationBannerCard(_ banner: MeetingsModel.DiarizationBanner) -> some View {
        HStack(spacing: 8) {
            if banner.showRetry {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.Popover.errorText)
                Text(banner.text)
                Spacer(minLength: 8)
                Button("Retry") {
                    model.separateSpeakersAgain()
                }
                .controlSize(.small)
            } else {
                ProgressView()
                    .controlSize(.small)
                Text(banner.text)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05))
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    /// The recap as a card above the transcript, once it exists (loaded from
    /// recap.md or just built).
    private func recapCard(_ recap: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Recap", systemImage: "wand.and.stars")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(recap)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05))
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    /// The transcript on the window's own background, in the system
    /// appearance, so header and transcript read as one surface in light and
    /// dark mode. The floating overlay keeps its dark palette.
    private func transcriptCard(_ transcript: TranscriptStore, isLive: Bool) -> some View {
        TranscriptList(transcript: transcript, ui: model.ui, isLive: isLive)
            .environment(\.transcriptPalette, .document)
            .padding(.horizontal, 6)
    }
}
