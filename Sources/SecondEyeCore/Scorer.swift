import CoreGraphics
import Foundation

public struct ScoredBox: Sendable {
    /// Normalized, top-left origin.
    public let rect: CGRect
    public let rule: Rule
    public let score: Double
    /// Per-rule placement scores. A rule that does not apply is missing.
    public let placement: [Rule: Double]
    public let prominence: Double?
    public let cleanEdges: Double
    public var zoom: Double { 1 / max(rect.width, rect.height) }
    let subject: Int?
}

/// Image in, best boxes out. An empty result is valid: not every scene deserves a box.
public func findCompositions(in image: CGImage, weights: Weights = Weights()) async throws -> [ScoredBox] {
    findCompositions(in: try await Scene.analyze(image, weights: weights), weights: weights)
}

public func findCompositions(in scene: Scene, weights: Weights = Weights()) -> [ScoredBox] {
    select(scoredCandidates(in: scene, weights: weights), weights)
}

/// Every crop that was considered, with its score. Input for `Stabilizer`.
public func scoredCandidates(in scene: Scene, weights: Weights = Weights()) -> [ScoredBox] {
    candidates(scene, weights).map { score($0.rect, subject: $0.subject, scene, weights) }
}

/// One given crop: an entry per subject, plus one without a subject, best first.
/// Used to compare the rules with photos and crops that people judged.
public func scored(_ crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), in scene: Scene,
                   weights: Weights = Weights()) -> [ScoredBox] {
    ([nil] + scene.subjects.indices.map(Optional.some))
        .map { score(crop, subject: $0, scene, weights) }
        .sorted { $0.score > $1.score }
}

func candidates(_ scene: Scene, _ w: Weights) -> [(rect: CGRect, subject: Int?)] {
    let photo = scene.aspect >= 1 ? 4.0 / 3 : 3.0 / 4

    /// Crop of the given pixel aspect with `point` at `anchor`, shifted to stay inside the image.
    func crop(_ point: CGPoint, at anchor: CGPoint, width: Double, aspect: Double) -> CGRect {
        let ratio = scene.aspect / aspect  // normalized height / normalized width
        let largest = min(1, 1 / ratio)
        // Zoom is limited by the longer normalized side.
        let width = min(max(width, largest / w.maxZoom), largest), height = width * ratio
        return CGRect(x: min(max(point.x - anchor.x * width, 0), 1 - width),
                      y: min(max(point.y - anchor.y * height, 0), 1 - height), width: width, height: height)
    }

    var result: [(CGRect, Int?)] = []
    for (i, s) in scene.subjects.enumerated() {
        for fill in [0.3, 0.5] {  // share of the crop the subject takes up
            func width(_ aspect: Double) -> Double {
                max(s.rect.width, s.rect.height * aspect / scene.aspect) / fill
            }
            for x in [1.0 / 3, 2.0 / 3] {
                for y in [1.0 / 3, 2.0 / 3] {
                    result.append((crop(s.center, at: CGPoint(x: x, y: y), width: width(photo), aspect: photo), i))
                }
            }
            result.append((crop(s.center, at: CGPoint(x: 0.5, y: 0.5), width: width(1), aspect: 1), i))
        }
    }

    // Fixed crops, so symmetric and horizon-only scenes are still considered.
    let whole = CGRect(x: 0, y: 0, width: 1, height: 1), middle = CGPoint(x: 0.5, y: 0.5)
    result.append((whole, nil))
    if !scene.subjects.isEmpty { result.append((whole, 0)) }
    // Symmetry axes are rarely in the exact middle of the photo, so search for the best one.
    let squares = [1, 0.8, 0.6, 0.4].flatMap { size -> [CGRect] in
        let width = crop(middle, at: middle, width: 1, aspect: 1).width * size
        return stride(from: width / 2, through: 1 - width / 2 + 1e-9, by: 0.02).map {
            crop(CGPoint(x: $0, y: 0.5), at: middle, width: width, aspect: 1)
        }
    }
    let symmetric = squares.map { (rect: $0, value: mirrorSymmetry(scene.luma, $0)) }.max { $0.value < $1.value }!
    result.append((symmetric.rect, nil))
    if let horizon = scene.horizon {
        for y in [1.0 / 3, 1.0 / 2, 2.0 / 3] {
            result.append((crop(CGPoint(x: 0.5, y: horizon.y), at: CGPoint(x: 0.5, y: y), width: 0.8, aspect: photo), nil))
        }
    }
    if let line = scene.line {
        // The line spans 65% of the crop's diagonal, so both ends stay inside.
        let width = line.length * hypot(scene.aspect, 1) / 0.65 / hypot(1, 1 / photo) / scene.aspect
        let center = CGPoint(x: (line.start.x + line.end.x) / 2, y: (line.start.y + line.end.y) / 2)
        result.append((crop(center, at: middle, width: width, aspect: photo), nil))
    }
    if let meeting = scene.meeting {
        for y in [1.0 / 3, 1.0 / 2, 2.0 / 3] {
            result.append((crop(meeting.point, at: CGPoint(x: 0.5, y: y), width: 0.75, aspect: photo), nil))
        }
    }
    if scene.columns.count >= 2 {
        // The shared height of the two longest edges fills 85% of the crop.
        let pair = scene.columns.prefix(2), ys = pair.map { [$0.start.y, $0.end.y] }
        let top = ys.map { $0.min()! }.max()!, bottom = ys.map { $0.max()! }.min()!
        if bottom - top > 0.2 {
            let x = pair.reduce(0) { $0 + ($1.start.x + $1.end.x) / 4 }
            result.append((crop(CGPoint(x: x, y: (top + bottom) / 2), at: middle,
                                width: (bottom - top) / 0.85 * photo / scene.aspect, aspect: photo), nil))
        }
    }
    return result
}

/// Best placement rule x quality. Thirds and center exclude each other, so adding them
/// up would punish every crop.
func score(_ rect: CGRect, subject index: Int?, _ scene: Scene, _ w: Weights) -> ScoredBox {
    let subject = index.map { scene.subjects[$0] }
    var placement: [Rule: Double] = [.center: centerScore(subject: subject, crop: rect, scene: scene, weights: w)]
    if let subject { placement[.thirds] = thirdsScore(subject: subject, crop: rect, weights: w) }
    placement[.horizon] = horizonScore(crop: rect, scene: scene, weights: w)
    placement[.diagonal] = diagonalScore(crop: rect, scene: scene, weights: w)
    placement[.leading] = leadingScore(crop: rect, scene: scene, weights: w)
    placement[.vertical] = verticalScore(crop: rect, scene: scene, weights: w)

    let clean = cleanEdgesScore(subject: subject, crop: rect, scene: scene)
    let quality = subject.map {
        ($0.prominence * w.prominence + clean * w.cleanEdges) / (w.prominence + w.cleanEdges)
    } ?? clean
    // Fixed order so ties always resolve the same way.
    // Leading lines run out of the picture by nature, so a busy border says nothing about them.
    func total(_ rule: Rule) -> Double { placement[rule].map { $0 * (rule == .leading ? 1 : quality) } ?? -1 }
    let best = Rule.allCases.max { total($0) < total($1) }!
    return ScoredBox(rect: rect, rule: best, score: total(best), placement: placement,
                     prominence: subject?.prominence, cleanEdges: clean, subject: index)
}

/// Best boxes first, at most one per subject, without heavy overlap.
func select(_ boxes: [ScoredBox], _ w: Weights) -> [ScoredBox] {
    var kept: [ScoredBox] = []
    for box in boxes.filter({ $0.score >= w.minScore }).sorted(by: { $0.score > $1.score }) {
        if kept.count == w.maxBoxes || box.score < (kept.first?.score ?? 0) - w.secondBoxMargin { break }
        if kept.contains(where: {
            iou($0.rect, box.rect) > w.maxOverlap || ($0.subject != nil && $0.subject == box.subject)
        }) { continue }
        kept.append(box)
    }
    return kept
}
