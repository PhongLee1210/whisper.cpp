import AppKit
import SwiftUI

/// Transcript body panel of the overlay: a hover toolbar at the top-right
/// (search, copy), the search field while open, the filter bar while a
/// speaker filter is set, and the scrolling transcript in overlay row style.
/// Rows show final text only; the live turn's interim text stays in the live
/// slot below.
struct TranscriptPanel: View {
    var store: CaptionStore

    @StateObject private var hover = PanelHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var ui = store.ui
        VStack(alignment: .leading, spacing: 6) {
            if ui.isSearching {
                searchRow
            }
            if let id = ui.filter {
                filterBar(id)
            }
            TranscriptList(transcript: store.transcript, ui: store.ui, rowStyle: .overlay)
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .speakerSurface(cornerRadius: SpeakerTokens.overlayRadius, glassID: "transcript")
        .overlay(alignment: .topTrailing) {
            hoverToolbar
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hover.isHovering)
        }
        // After the overlay, so the pointer on the toolbar still counts as
        // over the panel; before, the toolbar hid itself when reached.
        .onHover { hover.isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Caption transcript")
    }

    /// Search and copy appear only while the pointer is over the panel, so
    /// the resting transcript is nothing but rows. Search keeps the panel
    /// key while the field is open (`CaptionPanel.canBecomeKey`).
    @ViewBuilder
    private var hoverToolbar: some View {
        // Hidden while searching: the search row's Done sits in the same corner.
        if hover.isHovering, !store.ui.isSearching {
            HStack(spacing: 4) {
                Button {
                    store.ui.isSearching = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(ChipButtonStyle(size: 22))
                .help("Search transcript")
                .accessibilityLabel("Search transcript")
                Button {
                    copyTranscript()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(ChipButtonStyle(size: 22))
                .help("Copy transcript")
                .accessibilityLabel("Copy transcript")
                .disabled(store.transcript.turns.isEmpty)
            }
            .padding(8)
            .transition(.opacity)
        }
    }

    private var searchRow: some View {
        @Bindable var ui = store.ui
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(SpeakerTokens.tertiary)
                .accessibilityHidden(true)
            TextField("", text: $ui.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(SpeakerTokens.text)
                // A plain field ignores the prompt's color and draws it
                // near-black on the dark glass; draw the placeholder here.
                .overlay(alignment: .leading) {
                    if ui.searchQuery.isEmpty {
                        Text("Search transcript")
                            .font(.system(size: 13))
                            .foregroundStyle(SpeakerTokens.tertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Search transcript")
            Button("Done") {
                ui.isSearching = false
                ui.searchQuery = ""
            }
            .buttonStyle(ChipButtonStyle(size: 22, wide: true))
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .padding(.horizontal, 6)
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
        .padding(.horizontal, 6)
    }

    private func copyTranscript() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(store.transcript.plainText(), forType: .string)
    }
}

@MainActor
private final class PanelHoverState: ObservableObject {
    @Published var isHovering = false
}
