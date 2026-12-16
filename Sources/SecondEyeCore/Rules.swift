import CoreGraphics
import Foundation

/// Every tunable number. Defaults are starting guesses until tuned on real photos.
public struct Weights: Sendable {
    // Subjects
    public var maxSubjects = 3
    public var minProminence = 0.3
    public var faceProminence = 0.8
    /// Peak attention heat that counts as none / full. Flat textures such as gravel and
    /// brick still peak around 0.5...0.6.
    public var heatRange = 0.45...0.85
    /// A foreground object covering more of the view than this is a surface, not a subject.
    public var maxWholeArea = 0.8
    // Horizon gate
    public var horizonMinStep = 0.06
    public var horizonPeakToMean = 4.0
    public var horizonCoverage = 0.7
    // Diagonal gate and score. On CADB photos not used for tuning,
    // people agreed with 58% of our Diagonal labels (22% of all photos are diagonal).
    public var lineMinLength = 0.35
    /// Share of the crop's diagonal the line spans that counts as none / full.
    public var lineSpan = 0.3...0.5
    public var lineCoverage = 0.6...0.75
    /// Below the other rules, so a clear subject or horizon is not pushed out by a line.
    public var diagonalCap = 0.8
    // Leading lines: summed share of the crop's diagonal, and share of all tilted lines.
    public var leadingSpan = 0.5...0.75
    public var leadingShare = 0.25...0.4
    /// Two lines, like the rails of a track, are enough when hardly anything else is tilted.
    public var leadingShareOfTwo = 0.6
    public var leadingCap = 1.0
    // Verticals: summed share of the crop's height for the two longest upright edges.
    public var columnMinHeight = 0.3
    public var verticalSpan = 1.0...1.5
    public var verticalCap = 0.75
    // Tolerances, as a fraction of the crop (tilt in degrees)
    public var thirdsTolerance = 0.1
    public var centerTolerance = 0.08
    public var horizonTolerance = 0.06
    public var tiltTolerance = 3.0
    /// Crops are built on thirds points, so thirds is always near its maximum. The cap
    /// lets a symmetric centered crop win.
    public var thirdsCap = 0.88
    /// What a perfectly centered subject scores without any symmetry. Below `thirdsCap`, so
    /// thirds still wins when both are possible; symmetry adds the rest.
    public var centerBase = 0.8
    /// The same when the subject is also in the middle of the whole view: the user is
    /// pointing straight at it, so center beats thirds.
    public var centerBaseWhenAimed = 0.95
    public var aimTolerance = 0.08
    /// Raw mirror correlation that counts as no symmetry / full symmetry. Real symmetric
    /// photos measured 0.47...0.70, asymmetric ones mostly below 0.3.
    public var symmetryRange = 0.3...0.7
    // Quality
    public var prominence = 0.5
    public var cleanEdges = 0.5
    // Selection
    public var minScore = 0.55
    public var maxOverlap = 0.25
    /// A second box must score within this distance of the first.
    public var secondBoxMargin = 0.1
    public var maxBoxes = 2
    public var maxZoom = 4.0

    public init() {}
}

public enum Rule: String, Sendable, CaseIterable {
    case thirds = "Thirds"
    case center = "Center"
    case horizon = "Horizon"
    case diagonal = "Diagonal"
    case leading = "Leading lines"
    case vertical = "Verticals"
}

/// 1 at distance 0, falling off smoothly.
private func closeness(_ distance: Double, _ tolerance: Double) -> Double {
    exp(-distance * distance / (2 * tolerance * tolerance))
}

/// Position of an image point inside a crop, 0...1 on both axes.
private func position(_ p: CGPoint, in crop: CGRect) -> CGPoint {
    CGPoint(x: (p.x - crop.minX) / crop.width, y: (p.y - crop.minY) / crop.height)
}

/// Subject center close to one of the four thirds power points.
func thirdsScore(subject: Subject, crop: CGRect, weights: Weights) -> Double {
    let p = position(subject.center, in: crop)
    let dx = min(abs(p.x - 1 / 3), abs(p.x - 2 / 3)), dy = min(abs(p.y - 1 / 3), abs(p.y - 2 / 3))
    return weights.thirdsCap * closeness(hypot(dx, dy), weights.thirdsTolerance)
}

/// Subject in the middle, better still when the crop is symmetric.
/// Without a subject, only symmetry counts.
func centerScore(subject: Subject?, crop: CGRect, scene: Scene, weights: Weights) -> Double {
    let range = weights.symmetryRange
    let symmetry = unit((mirrorSymmetry(scene.luma, crop) - range.lowerBound) / (range.upperBound - range.lowerBound))
    guard let subject else { return symmetry }
    let p = position(subject.center, in: crop)
    let aimed = closeness(hypot(subject.center.x - 0.5, subject.center.y - 0.5), weights.aimTolerance)
    let base = weights.centerBase + (weights.centerBaseWhenAimed - weights.centerBase) * aimed
    return closeness(hypot(p.x - 0.5, p.y - 0.5), weights.centerTolerance) * (base + (1 - base) * symmetry)
}

/// Left/right correlation, 0...1. Each row's mean is removed first, otherwise
/// any plain sky gradient would count as perfectly symmetric.
func mirrorSymmetry(_ map: Map, _ crop: CGRect) -> Double {
    let c = Map.cells(crop)
    var product: Float = 0, energy: Float = 0
    for y in c.y {
        let mean = c.x.reduce(Float(0)) { $0 + map[$1, y] } / Float(c.x.count)
        for x in c.x {
            let a = map[x, y] - mean, b = map[c.x.upperBound - 1 - (x - c.x.lowerBound), y] - mean
            product += a * b
            energy += a * a
        }
    }
    guard energy / Float(c.x.count * c.y.count) > 0.0005 else { return 0 }
    return unit(Double(product / energy))
}

/// Level horizon on a thirds line or in the middle. People rate both equally (CADB: 2.92 near
/// a thirds line, 2.98 in the middle). nil when the crop has no horizon in it.
func horizonScore(crop: CGRect, scene: Scene, weights: Weights) -> Double? {
    guard let horizon = scene.horizon, horizon.y > crop.minY, horizon.y < crop.maxY else { return nil }
    let y = (horizon.y - crop.minY) / crop.height
    return closeness(min(abs(y - 1 / 3), abs(y - 1 / 2), abs(y - 2 / 3)), weights.horizonTolerance)
        * closeness(horizon.tiltDegrees ?? 0, weights.tiltTolerance)
}

private func ramp(_ x: Double, _ r: ClosedRange<Double>) -> Double { unit((x - r.lowerBound) / (r.upperBound - r.lowerBound)) }

/// Share of the crop's diagonal that a line spans.
private func span(_ line: Line, _ crop: CGRect, _ scene: Scene) -> Double {
    guard let part = line.part(in: crop) else { return 0 }
    let length = hypot((line.end.x - line.start.x) * scene.aspect, line.end.y - line.start.y)
    return (part.to - part.from) * length / hypot(crop.width * scene.aspect, crop.height)
}

/// A long, clearly visible tilted line running through the crop. nil when there is none.
func diagonalScore(crop: CGRect, scene: Scene, weights: Weights) -> Double? {
    guard let line = scene.line, line.part(in: crop) != nil else { return nil }
    return weights.diagonalCap * ramp(span(line, crop, scene), weights.lineSpan) * ramp(line.coverage, weights.lineCoverage)
}

/// Several lines that lead to one point well inside the crop. nil when they do not meet there.
func leadingScore(crop: CGRect, scene: Scene, weights: Weights) -> Double? {
    guard let meeting = scene.meeting, crop.contains(meeting.point) else { return nil }
    let p = position(meeting.point, in: crop), border = min(p.x, 1 - p.x, p.y, 1 - p.y)
    let spans = meeting.lines.map { span($0, crop, scene) * $0.coverage * $0.coverage }
    let visible = spans.filter { $0 > 0.05 }.count
    guard visible >= 3 || (visible == 2 && meeting.share >= weights.leadingShareOfTwo) else { return 0 }
    return weights.leadingCap * ramp(spans.reduce(0, +), weights.leadingSpan) * ramp(meeting.share, weights.leadingShare)
        * ramp(border, 0.1...0.2)
}

/// Two or more upright edges that run through most of the crop. nil without two of them.
func verticalScore(crop: CGRect, scene: Scene, weights: Weights) -> Double? {
    let heights = scene.columns.compactMap { l in l.part(in: crop).map { ($0.to - $0.from) * abs(l.end.y - l.start.y) / crop.height } }
        .sorted(by: >)
    guard heights.count >= 2 else { return nil }
    return weights.verticalCap * ramp(heights[0] + heights[1], weights.verticalSpan)
}

/// Subject fully inside, headroom above faces, quiet border.
func cleanEdgesScore(subject: Subject?, crop: CGRect, scene: Scene) -> Double {
    let inner = crop.insetBy(dx: crop.width * 0.08, dy: crop.height * 0.08)
    let border = scene.edge.mean(in: crop, excluding: inner), inside = scene.edge.mean(in: inner)
    let calm = 0.4 + 0.6 * unit(1 - border / (inside + 0.02) / 2)
    guard let subject else { return calm }

    let visible = subject.rect.intersection(crop)
    let shown = visible.isNull ? 0
        : visible.width * visible.height / (subject.rect.width * subject.rect.height)
    let headroom = subject.isFace ? unit((subject.rect.minY - crop.minY) / crop.height / 0.08) : 1
    return shown * shown * headroom * calm
}
