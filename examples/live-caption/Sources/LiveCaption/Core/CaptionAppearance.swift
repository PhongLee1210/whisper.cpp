import Foundation

enum CaptionAppearance {
    static let fontSizeKey = "caption.fontSize"
    static let fontSizeRange: ClosedRange<Double> = 14...28
    static let defaultFontSize: Double = 16

    static let backgroundOpacityKey = "caption.backgroundOpacity"
    static let backgroundOpacityRange: ClosedRange<Double> = 0.4...1.0
    static let defaultBackgroundOpacity: Double = 0.9

    static let minimumSurfaceAlpha: Double = 0.7

    static func surfaceAlpha(forOpacity opacity: Double) -> Double {
        let range = backgroundOpacityRange
        let clamped = min(max(opacity, range.lowerBound), range.upperBound)
        let fraction = (clamped - range.lowerBound) / (range.upperBound - range.lowerBound)
        return minimumSurfaceAlpha + (1 - minimumSurfaceAlpha) * fraction
    }

    static func fontSize(in defaults: UserDefaults) -> Double {
        let stored = defaults.object(forKey: fontSizeKey) as? Double ?? defaultFontSize
        return min(max(stored, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }
}
