import SwiftUI

private struct ForcesGlassFallbackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var forcesGlassFallback: Bool {
        get { self[ForcesGlassFallbackKey.self] }
        set { self[ForcesGlassFallbackKey.self] = newValue }
    }
}

enum GlassControlKind {
    case prominent
    case toggle(isOn: Bool, tint: Color)
    case plain
}

struct GlassIconButtonStyle: ButtonStyle {
    let kind: GlassControlKind
    var size: CGFloat = DesignTokens.Control.size

    func makeBody(configuration: Configuration) -> some View {
        GlassIconButtonBody(configuration: configuration, kind: kind, size: size)
    }
}

@MainActor
private final class ButtonHoverState: ObservableObject {
    @Published var isHovering = false
}

private struct GlassIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: GlassControlKind
    let size: CGFloat

    @StateObject private var hover = ButtonHoverState()
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHovering: Bool { hover.isHovering && isEnabled }

    var body: some View {
        configuration.label
            .font(.system(size: DesignTokens.Control.symbolSize, weight: .medium))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.primary.opacity(highlightOpacity)))
            .contentShape(Circle())
            .modifier(GlassCircleBackground(kind: kind, isEnabled: isEnabled))
            .brightness(kind.isProminent && isHovering && !configuration.isPressed ? 0.08 : 0)
            .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.5))
            .onHover { hover.isHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
    }

    private var highlightOpacity: Double {
        guard isHovering, !kind.isProminent else { return 0 }
        return configuration.isPressed ? 0.16 : 0.1
    }

    private var foreground: AnyShapeStyle {
        switch kind {
        case .prominent: AnyShapeStyle(Color.white)
        case let .toggle(isOn, tint): isOn ? AnyShapeStyle(tint) : AnyShapeStyle(isHovering ? .primary : .secondary)
        case .plain: AnyShapeStyle(isHovering ? .primary : .secondary)
        }
    }
}

private extension GlassControlKind {
    var isProminent: Bool {
        if case .prominent = self { return true }
        return false
    }
}

private struct GlassCircleBackground: ViewModifier {
    let kind: GlassControlKind
    let isEnabled: Bool

    @Environment(\.forcesGlassFallback) private var forcesFallback

    private var prominentTint: Color {
        isEnabled ? DesignTokens.Popover.accent : Color.gray
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !forcesFallback {
            switch kind {
            case .prominent:
                content.glassEffect(.regular.tint(prominentTint).interactive(), in: .circle)
            case let .toggle(isOn, tint):
                content.glassEffect(
                    isOn ? .regular.tint(tint.opacity(0.18)).interactive() : .regular.interactive(),
                    in: .circle
                )
            case .plain:
                content
            }
        } else {
            switch kind {
            case .prominent:
                content.background(Circle().fill(prominentTint))
            case let .toggle(isOn, tint):
                content.background(Circle().fill(isOn ? tint.opacity(0.18) : Color.clear))
            case .plain:
                content
            }
        }
    }
}

struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.forcesGlassFallback) private var forcesFallback

    var body: some View {
        if #available(macOS 26, *), !forcesFallback {
            GlassEffectContainer(spacing: DesignTokens.Control.groupSpacing * 2) {
                HStack(spacing: DesignTokens.Control.groupSpacing) { content }
            }
        } else {
            HStack(spacing: DesignTokens.Control.groupSpacing) { content }
                .padding(DesignTokens.Control.groupSpacing)
                .background(.quaternary, in: Capsule())
        }
    }
}

struct GlassIconToggle: View {
    @Binding var isOn: Bool
    let label: String
    let onSymbol: String
    let offSymbol: String
    let tint: Color

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: isOn ? onSymbol : offSymbol)
        }
        .buttonStyle(GlassIconButtonStyle(kind: .toggle(isOn: isOn, tint: tint)))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
