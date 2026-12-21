import AppKit
import SwiftUI

enum DesignTokens {

    static let primary = Color(hex: 0x1687E8)
    static let success = Color(hex: 0x18856C)

    enum Popover {
        static let width: CGFloat = 272
        static let padding: CGFloat = 12
        static let rowSpacing: CGFloat = 10
        static let accent = primary
        static let accentSymbol = Color.dynamic(light: 0x0B5FB0, dark: 0x7CC0FF)
        static let meSymbol = Color.dynamic(light: 0x0F6B56, dark: 0x6FDCBF)
        static let errorText = Color.dynamic(light: 0xB03A3A, dark: 0xFF8A80)
    }

    enum Control {
        static let size: CGFloat = 32
        static let symbolSize: CGFloat = 15
        static let groupSpacing: CGFloat = 4
        static let pillHeight: CGFloat = 26
        static let fieldHeight: CGFloat = 30
        static let fieldRadius: CGFloat = 9
        static let cardRadius: CGFloat = 16
    }

    enum Overlay {
        static let surface = Color(hex: 0x12181F)
        static let text = Color.white
        static let secondaryText = Color(hex: 0x9FB0C2)
        static let them = Color(hex: 0x7CC0FF)
        static let me = Color(hex: 0x6FDCBF)
        static let error = Color(hex: 0xFF8A80)
        static let stroke = Color.white.opacity(0.14)

        static func accent(for speaker: Speaker) -> Color {
            speaker == .them ? them : me
        }
    }

    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 24
    }

    enum Typography {
        static func caption(size: CGFloat) -> Font { .system(size: size, weight: .medium) }

        static func captionLineHeight(size: CGFloat) -> CGFloat {
            let font = NSFont.systemFont(ofSize: size, weight: .medium)
            return ceil(NSLayoutManager().defaultLineHeight(for: font))
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: 1.0
        )
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
    }
}
