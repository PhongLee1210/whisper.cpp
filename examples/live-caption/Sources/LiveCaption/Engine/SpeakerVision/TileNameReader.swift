import CoreGraphics
import Foundation
import Vision

/// OCR result for the name label of one tile.
struct NameReading: Sendable, Equatable {
    let text: String
    let confidence: Float
    /// Cleaned text lines found in the tile's crop, including `text`.
    let candidates: [String]
}

/// Reads the name label of a highlighted tile with Vision OCR.
/// Safe to share across the capture queue; results are cached per tile position.
final class TileNameReader: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [CGRect: Entry] = [:]

    private struct Entry {
        let reading: NameReading?
        let at: HostSeconds
    }

    private static let cacheLifetime: HostSeconds = 10
    private static let cacheGrid: CGFloat = 8

    func name(in image: CGImage, for tile: TileCandidate, at time: HostSeconds) -> NameReading? {
        let key = Self.cacheKey(for: tile, in: image)
        if let entry = lock.withLock({ cache[key] }), time - entry.at < Self.cacheLifetime {
            return entry.reading
        }

        let reading = recognize(in: image, tile: tile)
        lock.withLock { cache[key] = Entry(reading: reading, at: time) }
        return reading
    }

    /// Every cleaned text line in the whole image, for probe output.
    func allTextLines(in image: CGImage) -> [String] {
        observations(in: image).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return Self.clean(candidate.string)
        }
    }

    private func recognize(in image: CGImage, tile: TileCandidate) -> NameReading? {
        let pixelRect = Self.pixelRect(of: tile.rect, width: image.width, height: image.height)
        let crop: CGRect
        switch tile.shape {
        case .rect:
            let bandHeight = pixelRect.height * 0.25
            crop = CGRect(
                x: pixelRect.minX,
                y: pixelRect.maxY - bandHeight,
                width: pixelRect.width,
                height: bandHeight
            )
        case .circle:
            let diameter = pixelRect.width
            crop = CGRect(
                x: pixelRect.midX - 3 * diameter,
                y: pixelRect.maxY,
                width: 6 * diameter,
                height: 2.5 * diameter
            )
        }

        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clamped = crop.intersection(bounds)
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1,
              let cropped = image.cropping(to: clamped.integral)
        else { return nil }

        var lines: [Line] = []
        for observation in observations(in: cropped) {
            guard let candidate = observation.topCandidates(1).first,
                  let text = Self.clean(candidate.string) else { continue }
            let centerX = crop.minX + CGFloat(observation.boundingBox.midX) * crop.width
            lines.append(Line(text: text, confidence: candidate.confidence, centerX: centerX))
        }
        guard let picked = pick(from: lines, tile: tile, pixelRect: pixelRect) else { return nil }

        return NameReading(
            text: picked.text,
            confidence: picked.confidence,
            candidates: lines.map(\.text)
        )
    }

    private struct Line {
        let text: String
        let confidence: Float
        let centerX: CGFloat
    }

    /// Highest-confidence line; circles prefer the line horizontally nearest the
    /// ring, because wide crops can also catch neighbouring tiles' labels.
    private func pick(from lines: [Line], tile: TileCandidate, pixelRect: CGRect) -> Line? {
        guard !lines.isEmpty else { return nil }
        if tile.shape == .circle {
            let circleCenterX = pixelRect.midX
            return lines.min { lhs, rhs in
                let lhsDistance = abs(lhs.centerX - circleCenterX)
                let rhsDistance = abs(rhs.centerX - circleCenterX)
                return lhsDistance == rhsDistance ? lhs.confidence < rhs.confidence : lhsDistance < rhsDistance
            }
        }
        return lines.max { $0.confidence < $1.confidence }
    }

    private func observations(in image: CGImage) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
            return request.results ?? []
        } catch {
            return []
        }
    }

    private static func pixelRect(of normalized: CGRect, width: Int, height: Int) -> CGRect {
        CGRect(
            x: normalized.minX * CGFloat(width),
            y: normalized.minY * CGFloat(height),
            width: normalized.width * CGFloat(width),
            height: normalized.height * CGFloat(height)
        )
    }

    private static func cacheKey(for tile: TileCandidate, in image: CGImage) -> CGRect {
        let rect = pixelRect(of: tile.rect, width: image.width, height: image.height)
        return CGRect(
            x: (rect.minX / cacheGrid).rounded() * cacheGrid,
            y: (rect.minY / cacheGrid).rounded() * cacheGrid,
            width: (rect.width / cacheGrid).rounded() * cacheGrid,
            height: (rect.height / cacheGrid).rounded() * cacheGrid
        )
    }

    private static let roleSuffixes = ["(Guest)", "(External)", "(Unverified)", "(Organizer)"]

    /// Trims the raw line; returns nil for junk such as timestamps and mute hints.
    static func clean(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in roleSuffixes where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.count >= 2 else { return nil }
        if text.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil { return nil }
        switch text.lowercased() {
        case "muted", "mute", "unmute":
            return nil
        default:
            return text
        }
    }
}
