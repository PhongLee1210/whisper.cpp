import AppKit
import SwiftUI

struct ControlPopoverView: View {
    var store: CaptionStore
    /// The current meeting note; the caption under the note button shows its
    /// playbook and item count.
    var notes: NoteStore
    let playbooks: [Playbook]

    @Environment(\.openWindow) private var openWindow

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize
    @AppStorage(CaptionAppearance.backgroundOpacityKey)
    private var backgroundOpacity = CaptionAppearance.defaultBackgroundOpacity

    var body: some View {
        @Bindable var store = store

        VStack(alignment: .leading, spacing: DesignTokens.Popover.rowSpacing) {
            header

            HStack {
                GlassGroup {
                    runButton

                    GlassIconToggle(
                        isOn: $store.overlayVisible,
                        label: "Show overlay",
                        onSymbol: "eye",
                        offSymbol: "eye.slash",
                        tint: DesignTokens.Popover.accentSymbol
                    )

                    GlassIconToggle(
                        isOn: $store.overlayLocked,
                        label: "Lock overlay",
                        onSymbol: "lock",
                        offSymbol: "lock.open",
                        tint: DesignTokens.Popover.accentSymbol
                    )
                }

                Spacer(minLength: 8)

                GlassGroup {
                    modeButton(.log, symbol: "list.bullet.rectangle", label: "Log view")
                    modeButton(
                        .compact,
                        symbol: "rectangle.bottomthird.inset.filled",
                        label: "Compact view"
                    )
                }
            }

            HStack {
                GlassGroup {
                    GlassIconToggle(
                        isOn: Binding(
                            get: { store.isEnabled(.them) },
                            set: { store.setEnabled(.them, $0) }
                        ),
                        label: "Them · System audio",
                        onSymbol: "speaker.wave.2",
                        offSymbol: "speaker.slash",
                        tint: DesignTokens.Popover.accentSymbol
                    )

                    GlassIconToggle(
                        isOn: Binding(
                            get: { store.isEnabled(.me) },
                            set: { store.setEnabled(.me, $0) }
                        ),
                        label: "Me · Microphone",
                        onSymbol: "mic",
                        offSymbol: "mic.slash",
                        tint: DesignTokens.Popover.meSymbol
                    )
                }

                Spacer(minLength: 8)

                GlassGroup {
                    noteButton
                }
            }

            noteCaption

            messageSlot

            Divider()

            CompactSliderRow(
                icon: "textformat.size",
                value: $fontSize,
                range: CaptionAppearance.fontSizeRange,
                step: 1,
                valueText: "\(Int(fontSize.rounded())) pt",
                label: "Caption font size",
                accessibilityValue: "\(Int(fontSize.rounded())) points"
            )

            CompactSliderRow(
                icon: "circle.lefthalf.filled",
                value: $backgroundOpacity,
                range: CaptionAppearance.backgroundOpacityRange,
                step: 0.05,
                valueText: "\(Int((backgroundOpacity * 100).rounded()))%",
                label: "Caption background opacity",
                accessibilityValue: "\(Int((backgroundOpacity * 100).rounded())) percent"
            )

            VStack(alignment: .leading, spacing: 2) {
                Toggle("Save meeting audio", isOn: $store.saveAudio)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))
                    .help("Saves mic.m4a and system.m4a in the meeting folder, so speakers can be told apart after the meeting. Applies from the next Start.")
                Text("Saves call audio so speakers can be told apart after the meeting. Others on the call may need to consent.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(DesignTokens.Popover.padding)
        .frame(width: DesignTokens.Popover.width)
    }

    /// Opens the note window (the same draft the coach reads).
    private var noteButton: some View {
        Button {
            openWindow(id: "note")
        } label: {
            Label("Meeting note…", systemImage: "note.text")
        }
        .buttonStyle(GlassPillButtonStyle())
        .help("Write the meeting note the coach reads (⌃⌥K during the meeting)")
    }

    /// The note's playbook and item count; hidden when the note is blank.
    @ViewBuilder
    private var noteCaption: some View {
        if !notes.isBlank {
            let note = notes.parsed
            let title = playbooks.first { $0.id == note.playbookID }?.title ?? "No playbook"
            Text("\(title) · \(note.items.count) items")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                statusTitle
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Status: \(statusText)")

            Spacer()

            Text(participantsText)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Button {
                Task {
                    await store.shutdown()
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(GlassIconButtonStyle(kind: .plain, size: 24))
            .help("Quit Live Caption (⌘Q)")
            .accessibilityLabel("Quit Live Caption")
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    @ViewBuilder
    private var statusTitle: some View {
        if store.isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text("Live · \(store.transcript.elapsedLabel(HostClock.now()))")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
        } else {
            Text(statusText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }

    private var participantsText: String {
        "\(store.transcript.presentParticipants.count) in call"
    }

    private func modeButton(_ mode: OverlayMode, symbol: String, label: String) -> some View {
        Button {
            store.ui.mode = mode
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(
            GlassIconButtonStyle(
                kind: .toggle(isOn: store.ui.mode == mode, tint: DesignTokens.Popover.accentSymbol)
            )
        )
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(store.ui.mode == mode ? .isSelected : [])
    }

    private var statusText: String {
        switch store.status {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running: store.isPaused ? "Paused" : "Live"
        case .stopping: "Stopping…"
        case .permissionNeeded: "Permission required"
        case .failed: "Capture stopped"
        }
    }

    private var statusDotColor: Color {
        switch store.status {
        case .running: DesignTokens.success
        case .starting: DesignTokens.primary
        case .stopped, .stopping: .secondary
        case .permissionNeeded, .failed: DesignTokens.Popover.errorText
        }
    }

    @ViewBuilder
    private var runButton: some View {
        Button(action: performPrimaryAction) {
            if store.isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: store.isRunning ? "stop.fill" : "play.fill")
            }
        }
        .buttonStyle(GlassIconButtonStyle(kind: .prominent))
        .disabled(!store.canStart && !store.isRunning)
        .help(runButtonLabel)
        .accessibilityLabel(runButtonLabel)

        if store.isRunning {
            Button { store.togglePause() } label: {
                Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(GlassIconButtonStyle(kind: .plain))
            .help(store.isPaused ? "Resume captions" : "Pause captions")
            .accessibilityLabel(store.isPaused ? "Resume captions" : "Pause captions")
        }
    }

    private var runButtonLabel: String {
        switch store.status {
        case .stopped: "Start captions"
        case .running: "Stop captions"
        case .starting: "Starting…"
        case .stopping: "Stopping…"
        case .permissionNeeded: "Try again"
        case .failed: "Retry"
        }
    }

    private func performPrimaryAction() {
        store.toggleCapture()
    }

    @ViewBuilder
    private var messageSlot: some View {
        if !store.themEnabled && !store.meEnabled {
            Text("Turn on Them or Me to start.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        switch store.status {
        case let .permissionNeeded(kind):
            permissionMessage(kind)
        case let .failed(message):
            failureMessage(message)
        default:
            EmptyView()
        }

        if !store.isRunning && !store.isBusy, let meeting = store.lastMeeting {
            savedMeetingRow(meeting)
        }

        if let error = store.recorderError {
            failureMessage(error)
        }
    }

    /// The meeting saved by the last Stop, as a small card: what was saved,
    /// its editable title, and the keep / browse actions. Cleared by the next
    /// Start.
    private func savedMeetingRow(_ meeting: MeetingMeta) -> some View {
        @Bindable var store = store
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Control.cardRadius, style: .continuous)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: meeting.kept ? "star.fill" : "doc.text")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(meeting.kept ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.secondary))
                Text(savedMeetingSummary(meeting))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

            GlassTextField(placeholder: "Meeting title", text: $store.meetingTitleDraft) {
                store.renameLastMeeting(store.meetingTitleDraft)
            }
            .accessibilityLabel("Meeting title")

            HStack(spacing: DesignTokens.Spacing.xs) {
                Button {
                    store.keepLastMeeting()
                } label: {
                    Label(meeting.kept ? "Kept" : "Keep", systemImage: meeting.kept ? "star.fill" : "star")
                }
                .buttonStyle(GlassPillButtonStyle(prominent: !meeting.kept))
                .disabled(meeting.kept)
                .help(meeting.kept ? "This meeting is kept" : "Keep this meeting; drafts are deleted after 7 days")

                Button {
                    openWindow(id: "meetings")
                    // LSUIElement app: without activation the window opens
                    // behind the frontmost app.
                    NSApp.activate()
                } label: {
                    Label("Meetings", systemImage: "rectangle.stack")
                }
                .buttonStyle(GlassPillButtonStyle())

                Spacer(minLength: 0)
            }
        }
        .padding(DesignTokens.Spacing.s)
        .background(shape.fill(Color.primary.opacity(0.04)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Saved draft · 3 min" / "Kept · 3 min"; whole minutes, "<1" under a
    /// minute, never negative.
    private func savedMeetingSummary(_ meeting: MeetingMeta) -> String {
        let end = meeting.endedAt ?? meeting.startedAt
        let seconds = max(0, end.timeIntervalSince(meeting.startedAt))
        let minutes = seconds < 60 ? "<1" : "\(Int(seconds / 60))"
        return "\(meeting.kept ? "Kept" : "Saved draft") · \(minutes) min"
    }

    private func permissionMessage(_ kind: PermissionKind) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(DesignTokens.Popover.errorText)
                Text(permissionText(kind))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .accessibilityElement(children: .combine)

            Button("Open System Settings") {
                NSWorkspace.shared.open(kind.settingsURL)
            }
            .buttonStyle(GlassPillButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func permissionText(_ kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: "Allow Live Caption under Screen & System Audio Recording."
        case .microphone: "Allow Live Caption under Microphone."
        }
    }

    private func failureMessage(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
            Text(message)
                .font(.system(size: 12))
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(DesignTokens.Popover.errorText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Compact slider row

private struct CompactSliderRow: View {
    let icon: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    let label: String
    let accessibilityValue: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)

            Slider(value: snapped, in: range)
                .controlSize(.small)
                .labelsHidden()
                .tint(DesignTokens.Popover.accent)
                .accessibilityLabel(label)
                .accessibilityValue(accessibilityValue)

            Text(valueText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .help(label)
    }

    private var snapped: Binding<Double> {
        Binding(
            get: { min(max(value, range.lowerBound), range.upperBound) },
            set: { newValue in
                let snapped = (newValue / step).rounded() * step
                let next = min(max(snapped, range.lowerBound), range.upperBound)
                if next != value { value = next }
            }
        )
    }
}
