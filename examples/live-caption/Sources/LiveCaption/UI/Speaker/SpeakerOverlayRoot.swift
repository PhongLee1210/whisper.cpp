import SwiftUI

/// Root of the speaker caption window (Log or Compact, per `store.ui.mode`).
/// Contract used by OverlayPanelController:
/// - `onDragRect`: rect (in the hosting view's coordinates, SwiftUI `.global`) where a mouse-down
///   should move the window (drag handle + header background). `.zero` when there is none.
/// - `onContentHeight`: natural content height; the panel uses it only in Compact mode.
struct SpeakerOverlayRoot: View {
    var store: CaptionStore
    var onDragRect: ((CGRect) -> Void)? = nil
    var onContentHeight: ((CGFloat) -> Void)? = nil

    var body: some View {
        Group {
            switch store.ui.mode {
            case .log:
                SpeakerLogView(store: store, onDragRect: onDragRect)
            case .compact:
                SpeakerCompactView(store: store, onDragRect: onDragRect)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        onContentHeight?(height)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}
