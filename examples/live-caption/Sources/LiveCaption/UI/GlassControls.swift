import SwiftUI

private struct ForcesGlassFallbackKey: EnvironmentKey {
    static let defaultValue = false
}

private struct GlassNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var forcesGlassFallback: Bool {
        get { self[ForcesGlassFallbackKey.self] }
        set { self[ForcesGlassFallbackKey.self] = newValue }
    }

    /// The namespace that marks glass shapes (`glassEffectID`) so the
    /// `GlassEffectContainer` can morph between them; nil when the parts are
    /// plain surfaces (macOS 15 fallback).
    var glassNamespace: Namespace.ID? {
        get { self[GlassNamespaceKey.self] }
        set { self[GlassNamespaceKey.self] = newValue }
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

// MARK: - Text buttons and fields

/// Capsule text button on Liquid Glass, sized for the popover: the macOS 26
/// look for "Keep", "Meetings" and similar small actions, in place of the
/// default bordered push button. `prominent` tints the glass with the accent.
struct GlassPillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        GlassPillBody(configuration: configuration, prominent: prominent)
    }
}

private struct GlassPillBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool

    @StateObject private var hover = ButtonHoverState()
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcesGlassFallback) private var forcesFallback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHovering: Bool { hover.isHovering && isEnabled }

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 12)
            .frame(height: DesignTokens.Control.pillHeight)
            .background(Capsule().fill(Color.primary.opacity(prominent ? 0 : highlight)))
            .contentShape(Capsule())
            .modifier(PillBackground(prominent: prominent, isEnabled: isEnabled, forcesFallback: forcesFallback))
            .brightness(prominent && isHovering && !configuration.isPressed ? 0.08 : 0)
            .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.45))
            .onHover { hover.isHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
    }

    private var highlight: Double {
        guard isHovering else { return 0 }
        return configuration.isPressed ? 0.12 : 0.06
    }
}

private struct PillBackground: ViewModifier {
    let prominent: Bool
    let isEnabled: Bool
    let forcesFallback: Bool

    private var tint: Color { isEnabled ? DesignTokens.Popover.accent : .gray }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !forcesFallback {
            content.glassEffect(
                prominent ? .regular.tint(tint).interactive() : .regular.interactive(),
                in: .capsule
            )
        } else if prominent {
            content.background(Capsule().fill(tint))
        } else {
            content
                .background(Capsule().fill(.quaternary))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

/// Inline-edit field on a soft rounded well, like the fields in Control
/// Center and System Settings sheets: no bezel, a pencil hint, and an accent
/// ring while editing.
struct GlassTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool
    @Environment(\.forcesGlassFallback) private var forcesFallback

    private let shape = RoundedRectangle(cornerRadius: DesignTokens.Control.fieldRadius, style: .continuous)

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .focused($focused)
                // Return ends editing; the focus change below commits once.
                .onSubmit { focused = false }
            Image(systemName: "pencil")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .opacity(focused ? 0 : 1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: DesignTokens.Control.fieldHeight)
        .background(shape.fill(Color.primary.opacity(focused ? 0.03 : 0.05)))
        .overlay(
            shape.strokeBorder(
                focused ? DesignTokens.Popover.accent.opacity(0.7) : Color.primary.opacity(0.08),
                lineWidth: focused ? 1.5 : 1
            )
        )
        .contentShape(shape)
        .onTapGesture { focused = true }
        .onChange(of: focused) { _, isFocused in
            // Return or clicking away commits.
            if !isFocused { onSubmit() }
        }
    }
}
