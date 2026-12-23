import SwiftUI

/// Root of the one-window overlay: an optional body (transcript and/or coach
/// drawer), the header, and the live slot — bottom-aligned, so the live slot
/// never moves when the window changes state. All sizes come from
/// `OverlayGeometry`; the panel controller sizes the window from the same
/// numbers.
struct SpeakerOverlayRoot: View {
    var store: CaptionStore
    var coach: CoachState
    var onToggleCoach: (() -> Void)? = nil
    /// Fires when the appearance font size changes, so the panel controller
    /// can re-size the window (the slot height depends on it).
    var onFontSizeChanged: (() -> Void)? = nil

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize
    @Environment(\.forcesGlassFallback) private var forcesGlassFallback
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    private var showsBody: Bool { store.ui.showsTranscript || store.ui.showsCoach }

    var body: some View {
        parts
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .environment(\.colorScheme, .dark)
            .onChange(of: fontSize) { _, _ in onFontSizeChanged?() }
    }

    @ViewBuilder
    private var parts: some View {
        if #available(macOS 26, *), !forcesGlassFallback, !reduceTransparency {
            // One container so the parts read as one system and can morph
            // between states instead of popping.
            GlassEffectContainer(spacing: OverlayGeometry.partSpacing) {
                stack
            }
            .environment(\.glassNamespace, glass)
        } else {
            stack
        }
    }

    private var stack: some View {
        VStack(alignment: .center, spacing: OverlayGeometry.partSpacing) {
            if showsBody {
                bodyRow
                    .frame(height: OverlayGeometry.bodyHeight)
                    .transition(.opacity)
            }
            OverlayHeader(store: store, onToggleCoach: onToggleCoach)
                .frame(height: OverlayGeometry.headerHeight)
            LiveSlot(store: store)
        }
        // Transparent margin so glass edges never touch the window bounds.
        .padding(OverlayGeometry.windowInset)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsBody)
    }

    /// The optional body: the transcript, the coach drawer, or both side by
    /// side (coach fixed at 290 pt, transcript flexible).
    private var bodyRow: some View {
        HStack(spacing: OverlayGeometry.partSpacing) {
            if store.ui.showsTranscript {
                TranscriptPanel(store: store)
                    .frame(maxWidth: .infinity)
            }
            if store.ui.showsCoach {
                coachDrawer
            }
        }
    }

    private var coachDrawer: some View {
        let width: CGFloat? = store.ui.showsTranscript ? OverlayGeometry.coachWidth : nil
        return ScrollView(.vertical) {
            CoachCardView(coach: coach, hotKeyLabel: GlobalHotKey.coach.label, onClose: onToggleCoach)
                .padding(.top, 8)
        }
        // Drawer restored open at launch: build a card instead of showing
        // nothing (refresh() otherwise runs only when the drawer is opened).
        .onAppear { if coach.phase == .hidden { coach.refresh() } }
        .frame(minWidth: width, idealWidth: width, maxWidth: width ?? .infinity)
        .speakerSurface(cornerRadius: SpeakerTokens.overlayRadius, glassID: "coach")
    }
}
