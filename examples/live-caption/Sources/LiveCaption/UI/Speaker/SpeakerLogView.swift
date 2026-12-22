import AppKit
import SwiftUI

/// Full transcript window: header, participants, "now speaking", transcript, footer.
struct SpeakerLogView: View {
    var store: CaptionStore
    var onDragRect: ((CGRect) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            header
            ParticipantStack(store: store)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Layout.inset)
                .padding(.bottom, 10)
            NowSpeakingStrip(store: store)
            if let id = store.ui.filter { filterBar(id) }
            TranscriptList(transcript: store.transcript, ui: store.ui)
                .frame(maxHeight: .infinity)
            footer
        }
        .frame(width: SpeakerTokens.logWidth)
        .frame(maxHeight: .infinity)
        .foregroundStyle(.white)
        .speakerSurface(cornerRadius: SpeakerTokens.logRadius)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Layout.buttonGap) {
            // Drag zone: live status + empty space, extended up to the window top so it
            // also covers the handle. Never the buttons.
            HStack(spacing: 8) {
                SessionStatus(store: store)
                Spacer(minLength: 0)
            }
            .frame(height: Layout.button)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                let zone = CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.maxY)
                onDragRect?(store.overlayLocked ? .zero : zone)
            }

            CaptureControls(store: store)
            Button { store.ui.mode = .compact } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                .buttonStyle(ChipButtonStyle())
                .help("Compact")
                .accessibilityLabel("Switch to compact bar")
            Button { store.overlayLocked.toggle() } label: {
                Image(systemName: store.overlayLocked ? "lock" : "lock.open")
            }
            .buttonStyle(ChipButtonStyle())
            .help(store.overlayLocked ? "Unlock position" : "Lock position")
            .accessibilityLabel(store.overlayLocked ? "Unlock position" : "Lock position")
            Button { store.overlayVisible = false } label: { Image(systemName: "xmark") }
                .buttonStyle(ChipButtonStyle())
                .help("Hide")
                .accessibilityLabel("Hide caption window")
        }
        .padding(.horizontal, Layout.inset)
        // Same height locked or unlocked; the handle lives in the top padding.
        .padding(.top, Layout.headerTop)
        .padding(.bottom, 8)
        .overlay(alignment: .top) {
            if !store.overlayLocked {
                Capsule()
                    .fill(Color.white.opacity(0.3))
                    .frame(width: 36, height: 4)
                    .padding(.top, 6)
                    .accessibilityLabel("Drag to move")
            }
        }
    }

    private enum Layout {
        /// Leading and trailing content inset shared by header, participants, filter bar and footer.
        static let inset: CGFloat = 14
        static let headerTop: CGFloat = 14
        static let button: CGFloat = 28
        static let buttonGap: CGFloat = 6
    }

    private func filterBar(_ id: ParticipantID) -> some View {
        let person = store.transcript.participant(id)
        return HStack(spacing: 4) {
            Text("Showing only")
                .foregroundStyle(SpeakerTokens.secondary)
            Text(person?.displayName ?? "Speaker")
                .fontWeight(.bold)
                .foregroundStyle(SpeakerTokens.color(person))
            Spacer(minLength: 8)
            Button("Show everyone") { store.ui.filter = nil }
                .buttonStyle(ChipButtonStyle(size: 20, wide: true))
        }
        .font(.system(size: 12))
        .padding(.horizontal, Layout.inset)
        .padding(.top, 8)
    }

    private var footer: some View {
        @Bindable var ui = store.ui
        return HStack(spacing: 8) {
            if ui.isSearching {
                TextField("Search transcript", text: $ui.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(SpeakerTokens.text)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .onSubmit {}
                    .accessibilityLabel("Search transcript")
            } else {
                let count = store.transcript.turns.count
                Text(count == 1 ? "1 turn" : "\(count) turns")
                Spacer(minLength: 0)
            }
            Button("Copy") { copyTranscript() }
                .buttonStyle(ChipButtonStyle(size: 28, wide: true))
                .accessibilityLabel("Copy transcript")
                .disabled(store.transcript.turns.isEmpty)
            Button(ui.isSearching ? "Done" : "Search") {
                ui.isSearching.toggle()
                if !ui.isSearching { ui.searchQuery = "" }
            }
            .buttonStyle(ChipButtonStyle(size: 28, wide: true))
            .accessibilityLabel(ui.isSearching ? "Close search" : "Search transcript")
        }
        .font(.system(size: 11))
        .foregroundStyle(SpeakerTokens.tertiary)
        .padding(.horizontal, Layout.inset)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(SpeakerTokens.divider).frame(height: 1)
        }
    }

    private func copyTranscript() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(store.transcript.plainText(), forType: .string)
    }
}

/// "Live 12:04" while running, "Stopped" after.
struct SessionStatus: View {
    var store: CaptionStore
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            LiveDot(size: compact ? 7 : 8, isLive: store.isRunning && !store.isPaused)
            if !compact {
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
        }
        .accessibilityElement(children: .combine)
    }

    private var elapsedEnd: HostSeconds {
        if store.isRunning { return HostClock.now() }
        return store.transcript.turns.map(\.endTime).max() ?? store.transcript.sessionStart ?? 0
    }
}

/// Pause/Resume and Stop while recording; Start (new meeting) while stopped.
/// Clickable only when the overlay is unlocked (locked is click-through).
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

/// Active speaker badge, name and a level meter driven by that speaker's audio level.
struct NowSpeakingStrip: View {
    var store: CaptionStore

    var body: some View {
        let transcript = store.transcript
        if let id = transcript.activeSpeakerId, let person = transcript.participant(id) {
            let color = SpeakerTokens.color(person)
            HStack(spacing: 10) {
                SpeakerAvatar(participant: person, ring: color)
                    .padding(SpeakerTokens.ring)
                (Text(person.displayName).font(.system(size: 13, weight: .bold)).foregroundStyle(color)
                    + Text(" is speaking").font(.system(size: 12)).foregroundStyle(SpeakerTokens.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                LevelMeter(level: transcript.levels[id] ?? 0, color: color)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
            .padding(.horizontal, 10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(person.displayName) is speaking")
        }
    }
}

struct LevelMeter: View {
    let level: Float
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let shape: [CGFloat] = [4, 10, 16, 8, 14, 6, 10]

    var body: some View {
        // RMS of 0.1 or more fills the meter; silence keeps a low idle shape.
        let gain = 0.4 + 0.6 * CGFloat(min(1, max(0, level) / 0.1))
        HStack(alignment: .center, spacing: 3) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: max(3, Self.shape[index] * gain))
            }
        }
        .frame(width: 44, height: 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: gain)
        .accessibilityHidden(true)
    }
}
