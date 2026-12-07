import CoreGraphics
import CoreText
import Foundation

/// Synthetic-frame self test for the speaker-vision stage. Prints PASS/FAIL per
/// check; returns true when everything passed.
enum VisionSelfTest {
    static func run() -> Bool {
        var passed = true
        func check(_ name: String, _ condition: Bool) {
            if condition {
                print("PASS \(name)")
            } else {
                print("FAIL \(name)")
                passed = false
            }
        }

        check("hue-distance", ActiveTileDetector.hueDistance(350, 5) == 15)

        let tileRect = CGRect(x: 100 / 1280.0, y: 100 / 720.0, width: 400 / 1280.0, height: 240 / 720.0)
        let circleRect = CGRect(x: 700 / 1280.0, y: 200 / 720.0, width: 80 / 1280.0, height: 80 / 720.0)
        let buttonRect = CGRect(x: 940 / 1280.0, y: 520 / 720.0, width: 120 / 1280.0, height: 40 / 720.0)

        guard let image = syntheticImage() else {
            print("FAIL synthetic-image")
            return false
        }

        let detector = ActiveTileDetector(profile: .teams)
        let candidates = RGBAImage(cgImage: image).map { detector.detect($0) } ?? []

        let hasRect = candidates.contains { $0.shape == .rect && matches($0.rect, tileRect) }
        let hasCircle = candidates.contains { $0.shape == .circle && matches($0.rect, circleRect) }
        check("detect-rect", hasRect)
        check("detect-circle", hasCircle)
        check("reject-filled-button", !candidates.contains { matches($0.rect, buttonRect) })
        if !hasRect || !hasCircle {
            let list = candidates.map { "\($0.shape.rawValue) \(String(format: "%.3f,%.3f,%.3f,%.3f", $0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height))" }
            print("  detected: \(list.isEmpty ? "none" : list.joined(separator: "; "))")
        }

        let reader = TileNameReader()
        let rectTile = candidates.first { $0.shape == .rect && matches($0.rect, tileRect) }
        let circleTile = candidates.first { $0.shape == .circle && matches($0.rect, circleRect) }
        let rectReading = rectTile.flatMap { reader.name(in: image, for: $0, at: HostClock.now()) }
        let circleReading = circleTile.flatMap { reader.name(in: image, for: $0, at: HostClock.now()) }

        passed = nameCheck("read-rect-name", rectReading, expected: "alice smith") && passed
        passed = nameCheck("read-circle-name", circleReading, expected: "bob lee") && passed

        return passed
    }

    private static func nameCheck(_ name: String, _ reading: NameReading?, expected: String) -> Bool {
        let matched = reading?.text.lowercased().contains(expected) ?? false
        if matched {
            print("PASS \(name)")
        } else {
            print("FAIL \(name)")
            print("  reading: \(reading?.text ?? "nil")")
        }
        return matched
    }

    private static func matches(_ a: CGRect, _ b: CGRect, tolerance: Double = 0.02) -> Bool {
        abs(a.minX - b.minX) <= tolerance
            && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance
            && abs(a.height - b.height) <= tolerance
    }

    /// 1280x720 dark frame with an outlined rect tile ("Alice Smith" in its bottom
    /// band), an outlined circle ("Bob Lee" below it), and a filled button.
    private static func syntheticImage() -> CGImage? {
        let width = 1280
        let height = 720
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(red: 0x20 / 255.0, green: 0x20 / 255.0, blue: 0x20 / 255.0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))

        // #5B5FC7, hue 237.
        let ringRed = 91.0 / 255.0
        let ringGreen = 95.0 / 255.0
        let ringBlue = 199.0 / 255.0
        context.setStrokeColor(red: ringRed, green: ringGreen, blue: ringBlue, alpha: 1)
        context.setFillColor(red: ringRed, green: ringGreen, blue: ringBlue, alpha: 1)
        context.setLineWidth(4)

        context.stroke(flipped(CGRect(x: 100, y: 100, width: 400, height: 240), height: CGFloat(height)))
        context.strokeEllipse(in: flipped(CGRect(x: 700, y: 200, width: 80, height: 80), height: CGFloat(height)))
        context.fill(flipped(CGRect(x: 940, y: 520, width: 120, height: 40), height: CGFloat(height)))

        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        drawText("Alice Smith", fontSize: 28, in: context, visualBaseline: CGPoint(x: 110, y: 322), centered: false)
        drawText("Bob Lee", fontSize: 24, in: context, visualBaseline: CGPoint(x: 740, y: 320), centered: true)

        return context.makeImage()
    }

    /// The bitmap context is bottom-left origin; tile rects are top-left origin.
    private static func flipped(_ rect: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: height - rect.minY - rect.height, width: rect.width, height: rect.height)
    }

    private static func drawText(
        _ text: String, fontSize: CGFloat, in context: CGContext, visualBaseline: CGPoint, centered: Bool
    ) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attributed)

        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = centered ? visualBaseline.x - lineWidth / 2 : visualBaseline.x
        context.textPosition = CGPoint(x: x, y: CGFloat(context.height) - visualBaseline.y)
        CTLineDraw(line, context)
    }
}
