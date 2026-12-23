import SwiftUI

/// AppKit bridge: "Open in Meetings" from the overlay. The popover (a SwiftUI
/// scene) captures its `openWindow` action here on first appear; the overlay
/// panel lives outside the scene graph and cannot open scene windows itself.
@MainActor
enum MeetingsWindowBridge {
    static var open: (() -> Void)?
}

/// Header glass of the one-window overlay, always 44 pt: live status and
/// elapsed time, the speaker color key (click a key to filter the transcript
/// to that speaker), then pause / stop, the transcript and coach toggles, and
/// hide. Empty header space drags the window; buttons always win over the
/// drag because they sit above the drag handle.
struct OverlayHeader: View {
    var store: CaptionStore
    var onToggleCoach: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            SessionStatus(store: store)
            speakerKey
            Spacer(minLength: 0)
            controls
            divider
            transcriptToggle
            coachToggle
            hideButton
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: OverlayGeometry.headerHeight)
        // Empty header space falls through to an AppKit drag handle.
        // SwiftUI's WindowDragGesture does nothing here: the panel is
        // non-activating and never key (ui-e2e drag check).
        .background(WindowDragHandle())
        .speakerSurface(cornerRadius: SpeakerTokens.overlayRadius, glassID: "header")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Caption window controls")
    }

    /// Color key: one small rule + name per live speaker (Others, You). The
    /// rule is the only per-turn mark in the overlay, so the key is how
    /// colors are told apart; clicking filters the transcript.
    private var speakerKey: some View {
        HStack(spacing: 12) {
            ForEach(store.transcript.presentParticipants) { person in
                keyButton(person)
            }
        }
        .padding(.leading, 6)
    }

    private func keyButton(_ person: Participant) -> some View {
        Button {
            store.ui.toggleFilter(person.id)
        } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(SpeakerTokens.color(person))
                    .frame(width: 10, height: 3)
                    .accessibilityHidden(true)
                Text(person.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SpeakerTokens.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .help("Show only \(person.displayName)")
        .accessibilityLabel("Show only \(person.displayName)")
        .accessibilityAddTraits(store.ui.filter == person.id ? [.isSelected] : [])
    }

    /// Pause/stop while running; after Stop the window stays up, so the
    /// controls become "Open in Meetings" until it is hidden.
    @ViewBuilder
    private var controls: some View {
        if store.isRunning {
            CaptureControls(store: store, size: 26)
        } else if store.isBusy {
            ProgressView()
                .controlSize(.small)
                .frame(width: 26, height: 26)
        } else {
            Button {
                MeetingsWindowBridge.open?()
            } label: {
                Image(systemName: "rectangle.stack")
            }
            .buttonStyle(ChipButtonStyle(size: 26))
            .help("Open in Meetings")
            .accessibilityLabel("Open in Meetings")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(SpeakerTokens.divider)
            .frame(width: 1, height: 18)
            .accessibilityHidden(true)
    }

    private var transcriptToggle: some View {
        Button {
            store.ui.showsTranscript.toggle()
        } label: {
            Image(systemName: "list.bullet.rectangle")
        }
        .buttonStyle(ToggleChipStyle(isOn: store.ui.showsTranscript))
        .help("Transcript")
        .accessibilityLabel("Transcript")
        .accessibilityValue(store.ui.showsTranscript ? "Shown" : "Hidden")
        .accessibilityAddTraits(store.ui.showsTranscript ? [.isSelected] : [])
    }

    private var coachToggle: some View {
        Button {
            onToggleCoach?()
        } label: {
            Image(systemName: "text.bubble")
        }
        .buttonStyle(ToggleChipStyle(isOn: store.ui.showsCoach, tint: Color(hex: 0xF2C46D)))
        .help("Reply coach (\(GlobalHotKey.coach.label))")
        .accessibilityLabel("Reply coach")
        .accessibilityValue(store.ui.showsCoach ? "Shown" : "Hidden")
        .accessibilityAddTraits(store.ui.showsCoach ? [.isSelected] : [])
    }

    private var hideButton: some View {
        Button {
            store.overlayVisible = false
        } label: {
            Image(systemName: "minus")
        }
        .buttonStyle(ChipButtonStyle(size: 26))
        .help("Hide caption window")
        .accessibilityLabel("Hide caption window")
    }
}

/// Header toggle chip: the plain chip look when off, a tinted fill when on.
struct ToggleChipStyle: ButtonStyle {
    var isOn: Bool
    var tint: Color = Color(hex: 0x7CC0FF)
    var size: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isOn ? tint : SpeakerTokens.control)
            .frame(minWidth: size, minHeight: size)
            .background(
                Capsule().fill(
                    isOn ? tint.opacity(0.28) : Color.white.opacity(configuration.isPressed ? 0.18 : 0.08)
                )
            )
            .contentShape(Capsule())
    }
}

/// "Live 12:04" while running, "Stopped 34:12" after.
struct SessionStatus: View {
    var store: CaptionStore

    var body: some View {
        HStack(spacing: 8) {
            LiveDot(size: 8, isLive: store.isRunning && !store.isPaused)
            Text(store.isRunning ? (store.isPaused ? "Paused" : "Live") : "Stopped")
                .font(.system(size: 13, weight: .bold))
            if store.transcript.sessionStart != nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(store.transcript.elapsedLabel(elapsedEnd))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(SpeakerTokens.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var elapsedEnd: HostSeconds {
        if store.isRunning { return HostClock.now() }
        return store.transcript.turns.map(\.endTime).max() ?? store.transcript.sessionStart ?? 0
    }
}

/// Pause/Resume and Stop while recording.
struct CaptureControls: View {
    var store: CaptionStore
    var size: CGFloat = 28

    var body: some View {
        if store.isRunning {
            Button { store.togglePause() } label: {
                Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(ChipButtonStyle(size: size))
            .help(store.isPaused ? "Resume captions" : "Pause captions")
            .accessibilityLabel(store.isPaused ? "Resume captions" : "Pause captions")
            Button { Task { await store.stop() } } label: { Image(systemName: "stop.fill") }
                .buttonStyle(ChipButtonStyle(size: size))
                .help("Stop and save meeting")
                .accessibilityLabel("Stop captions")
        } else if store.isBusy {
            ProgressView()
                .controlSize(.small)
                .frame(width: size, height: size)
        } else {
            Button { Task { await store.start() } } label: { Image(systemName: "record.circle") }
                .buttonStyle(ChipButtonStyle(size: size))
                .disabled(!store.canStart)
                .help("Start a new recording")
                .accessibilityLabel("Start captions")
        }
    }
}

/// Drag handle behind the header's controls: a mouse-down on empty header
/// space moves the window with the pointer until mouse-up. A local tracking
/// loop, not `performDrag(with:)` or `WindowDragGesture`: neither moved this
/// non-activating, never-key panel (ui-e2e drag check). Each move posts
/// `didMoveNotification`, so the controller saves the new anchor.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragHandleView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragHandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let start = NSEvent.mouseLocation
            let origin = window.frame.origin
            window.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { event, stop in
                guard let event, event.type == .leftMouseDragged else {
                    stop.pointee = true
                    return
                }
                let now = NSEvent.mouseLocation
                window.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
            }
        }
    }
}
