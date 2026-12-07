import AppKit
import SwiftUI

/// Dark glass panel: Liquid Glass on macOS 26, HUD material on macOS 15. No shadow.
struct SpeakerSurface: ViewModifier {
    let cornerRadius: CGFloat

    @AppStorage(CaptionAppearance.backgroundOpacityKey)
    private var opacity = CaptionAppearance.defaultBackgroundOpacity
    @Environment(\.forcesGlassFallback) private var forcesFallback
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let alpha = reduceTransparency ? 1 : SpeakerTokens.surfaceAlpha(opacity: opacity)
        let tinted = content
            .background(shape.fill(SpeakerTokens.surface.opacity(alpha)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(SpeakerTokens.stroke, lineWidth: 1))

        if #available(macOS 26, *), !forcesFallback, !reduceTransparency {
            tinted.glassEffect(.regular, in: shape)
        } else {
            tinted.background(HUDMaterial().clipShape(shape))
        }
    }
}

extension View {
    func speakerSurface(cornerRadius: CGFloat) -> some View {
        modifier(SpeakerSurface(cornerRadius: cornerRadius))
    }
}

private struct HUDMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
