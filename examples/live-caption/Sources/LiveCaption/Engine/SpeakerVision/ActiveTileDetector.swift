import CoreGraphics
import Foundation

/// Hue-based description of the active-speaker ring. The hue test uses circular
/// distance with a generous tolerance because the ring pulses its alpha, which
/// shifts saturation and brightness but not hue.
struct RingProfile: Sendable {
    var hue: Double
    var hueTolerance = 14.0
    var minSaturation = 0.30
    var minValue = 0.30

    /// Teams' ring purple; the probe overrides this with `--ring-hue`.
    static let teams = RingProfile(hue: 237)
}

/// One highlighted tile, best first.
struct TileCandidate: Sendable, Equatable {
    enum Shape: String, Sendable {
        case rect
        case circle
    }

    let shape: Shape
    /// Normalized 0...1, origin top-left.
    let rect: CGRect
    let confidence: Double
}

/// Finds the tile whose outline matches the meeting app's active-speaker ring.
struct ActiveTileDetector: Sendable {
    var profile: RingProfile

    static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    /// Returns accepted ring candidates, highest confidence first.
    func detect(_ image: RGBAImage) -> [TileCandidate] {
        let mask = hueMask(image)
        let width = image.width
        let height = image.height
        let pixelCount = width * height

        var candidates: [TileCandidate] = []
        for component in connectedComponents(mask: mask, width: width, height: height) {
            guard min(component.rect.width, component.rect.height) >= 14 else { continue }
            guard Double(component.area) <= 0.95 * Double(pixelCount) else { continue }
            if let candidate = scoreComponent(component.rect, mask: mask, width: width, height: height) {
                candidates.append(candidate)
            }
        }
        return candidates.sorted { $0.confidence > $1.confidence }
    }

    private struct Component {
        let rect: CGRect
        let area: Int
    }

    private func hueMask(_ image: RGBAImage) -> [Bool] {
        let width = image.width
        let height = image.height
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (hue, saturation, value) = image.hsv(x: x, y: y)
                mask[y * width + x] = Self.hueDistance(hue, profile.hue) <= profile.hueTolerance
                    && saturation >= profile.minSaturation
                    && value >= profile.minValue
            }
        }
        return mask
    }

    /// 8-neighbour connected components, iterative flood fill (no recursion).
    private func connectedComponents(mask: [Bool], width: Int, height: Int) -> [Component] {
        let pixelCount = width * height
        var labels = [Int](repeating: -1, count: pixelCount)
        var stack: [Int] = []
        var components: [Component] = []

        for start in 0..<pixelCount where mask[start] && labels[start] < 0 {
            let label = components.count
            labels[start] = label
            stack.append(start)

            var minX = width
            var maxX = 0
            var minY = height
            var maxY = 0
            var area = 0

            while let index = stack.popLast() {
                let x = index % width
                let y = index / width
                area += 1
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)

                for dy in -1...1 {
                    for dx in -1...1 {
                        guard dx != 0 || dy != 0 else { continue }
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let neighbor = ny * width + nx
                        guard mask[neighbor], labels[neighbor] < 0 else { continue }
                        labels[neighbor] = label
                        stack.append(neighbor)
                    }
                }
            }

            components.append(Component(
                rect: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
                area: area
            ))
        }
        return components
    }

    private struct ShapeScore {
        let shape: TileCandidate.Shape
        let hitFraction: Double
        let interiorFill: Double
    }

    /// Scores the component's bounding box as both shapes; filled blobs (buttons,
    /// badges) are rejected by the interior-fill test.
    private func scoreComponent(_ box: CGRect, mask: [Bool], width: Int, height: Int) -> TileCandidate? {
        var scores = [ShapeScore(
            shape: .rect,
            hitFraction: rectOutlineHitFraction(box: box, mask: mask, width: width, height: height),
            interiorFill: rectInteriorFill(box: box, mask: mask, width: width, height: height)
        )]

        let aspect = box.width / box.height
        if (0.8...1.25).contains(aspect) {
            scores.append(ShapeScore(
                shape: .circle,
                hitFraction: circleHitFraction(box: box, mask: mask, width: width, height: height),
                interiorFill: circleInteriorFill(box: box, mask: mask, width: width, height: height)
            ))
        }

        let eligible = scores.filter { $0.interiorFill <= 0.10 }
        guard let best = eligible.max(by: { $0.hitFraction < $1.hitFraction }) else { return nil }

        let threshold = best.shape == .circle ? 0.6 : 0.7
        guard best.hitFraction >= threshold else { return nil }

        return TileCandidate(
            shape: best.shape,
            rect: CGRect(
                x: Double(box.minX) / Double(width),
                y: Double(box.minY) / Double(height),
                width: Double(box.width) / Double(width),
                height: Double(box.height) / Double(height)
            ),
            confidence: best.hitFraction * (1 - best.interiorFill)
        )
    }

    /// Samples each edge between the rounded corners (15%...85%); a point hits when
    /// mask pixels sit within 3 px of the edge, looking inward.
    private func rectOutlineHitFraction(box: CGRect, mask: [Bool], width: Int, height: Int) -> Double {
        var hits = 0
        for i in 0..<24 {
            let fraction = 0.15 + 0.70 * Double(i) / 23.0
            let alongX = box.minX + fraction * box.width
            let alongY = box.minY + fraction * box.height
            if edgeHasMask(alongX, y: box.minY, dx: 0, dy: 1, mask: mask, width: width, height: height) { hits += 1 }
            if edgeHasMask(alongX, y: box.maxY, dx: 0, dy: -1, mask: mask, width: width, height: height) { hits += 1 }
            if edgeHasMask(box.minX, y: alongY, dx: 1, dy: 0, mask: mask, width: width, height: height) { hits += 1 }
            if edgeHasMask(box.maxX, y: alongY, dx: -1, dy: 0, mask: mask, width: width, height: height) { hits += 1 }
        }
        return Double(hits) / 96.0
    }

    private func edgeHasMask(
        _ x: Double, y: Double, dx: Double, dy: Double, mask: [Bool], width: Int, height: Int
    ) -> Bool {
        let baseX = Int(x.rounded())
        let baseY = Int(y.rounded())
        for step in 0...3 {
            let sampleX = baseX + Int(dx * Double(step))
            let sampleY = baseY + Int(dy * Double(step))
            if sampleX >= 0, sampleX < width, sampleY >= 0, sampleY < height,
               mask[sampleY * width + sampleX] {
                return true
            }
        }
        return false
    }

    /// Samples 72 angles; a point hits when mask pixels sit at radius r-3...r.
    private func circleHitFraction(box: CGRect, mask: [Bool], width: Int, height: Int) -> Double {
        let centerX = box.midX
        let centerY = box.midY
        let radius = (box.width + box.height) / 4
        guard radius > 0 else { return 0 }

        var hits = 0
        for i in 0..<72 {
            let angle = Double(i) * 2.0 * .pi / 72.0
            let cosine = cos(angle)
            let sine = sin(angle)
            for step in 0...3 {
                let sampleRadius = radius - Double(step)
                let sampleX = Int((centerX + sampleRadius * cosine).rounded())
                let sampleY = Int((centerY + sampleRadius * sine).rounded())
                if sampleX >= 0, sampleX < width, sampleY >= 0, sampleY < height,
                   mask[sampleY * width + sampleX] {
                    hits += 1
                    break
                }
            }
        }
        return Double(hits) / 72.0
    }

    private func rectInteriorFill(box: CGRect, mask: [Bool], width: Int, height: Int) -> Double {
        let inner = box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)
        guard inner.width > 0, inner.height > 0 else { return 1 }

        var hits = 0
        for j in 0..<8 {
            for i in 0..<8 {
                let x = Int((inner.minX + inner.width * (Double(i) + 0.5) / 8).rounded())
                let y = Int((inner.minY + inner.height * (Double(j) + 0.5) / 8).rounded())
                if x >= 0, x < width, y >= 0, y < height, mask[y * width + x] { hits += 1 }
            }
        }
        return Double(hits) / 64.0
    }

    private func circleInteriorFill(box: CGRect, mask: [Bool], width: Int, height: Int) -> Double {
        let centerX = box.midX
        let centerY = box.midY
        let radius = (box.width + box.height) / 4 * 0.6
        guard radius > 0 else { return 1 }

        var hits = 0
        var samples = 0
        for j in 0..<8 {
            for i in 0..<8 {
                let x = centerX - radius + 2 * radius * (Double(i) + 0.5) / 8
                let y = centerY - radius + 2 * radius * (Double(j) + 0.5) / 8
                let dx = x - centerX
                let dy = y - centerY
                guard dx * dx + dy * dy <= radius * radius else { continue }
                samples += 1
                let pixelX = Int(x.rounded())
                let pixelY = Int(y.rounded())
                if pixelX >= 0, pixelX < width, pixelY >= 0, pixelY < height,
                   mask[pixelY * width + pixelX] {
                    hits += 1
                }
            }
        }
        return samples > 0 ? Double(hits) / Double(samples) : 1
    }
}
