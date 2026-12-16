import CoreGraphics
import Foundation

/// A box that stays put between frames. `id` is stable for as long as it is on screen.
public struct SteadyBox: Sendable, Identifiable, Equatable {
    public let id: Int
    public let rect: CGRect
    public let rule: Rule
    public let score: Double
    public var zoom: Double { 1 / max(rect.width, rect.height) }
}

/// Turns independent per-frame results into calm boxes: a box must last a moment before it
/// shows, survives short dropouts, and is only replaced by a clearly better one.
public struct Stabilizer: Sendable {
    public struct Settings: Sendable {
        public var showAfter = 0.4      // seconds a box must last before it shows
        public var holdFor = 1.2        // seconds a visible box survives without support
        public var dropScore = 0.42     // below `Weights.minScore`, so boxes don't blink at the limit
        public var replaceMargin = 0.12 // how much better a newcomer must be
        public var sameBox = 0.4        // minimum IoU to count as the same box
        public var smoothing = 0.3      // share of the new position taken per frame
        public init() {}
    }

    private struct Track {
        let id: Int
        var rect: CGRect
        var rule: Rule
        var score: Double
        let born: Double
        var seen: Double
        var visible = false
    }

    public var settings = Settings()
    private let weights: Weights
    private var tracks: [Track] = []
    private var nextID = 0

    public init(weights: Weights = Weights()) { self.weights = weights }

    /// `candidates` are all scored crops of this frame, not only the winners: a box that is
    /// still good should stay even when another crop scores slightly higher this time.
    /// `motion` is how far the picture moved since the last call, so boxes travel with the scene.
    /// nil means the frames don't match (abrupt movement): unsupported boxes leave at once.
    public mutating func update(_ candidates: [ScoredBox], at time: Double, motion: CGVector? = .zero) -> [SteadyBox] {
        let s = settings
        for i in tracks.indices {
            tracks[i].rect = tracks[i].rect.offsetBy(dx: motion?.dx ?? 0, dy: motion?.dy ?? 0)
            let match = candidates
                .filter { $0.score >= s.dropScore }
                .map { (box: $0, overlap: iou($0.rect, tracks[i].rect)) }
                .filter { $0.overlap >= s.sameBox }
                .max { $0.overlap < $1.overlap }
            guard let box = match?.box else { continue }
            let a = s.smoothing, old = tracks[i].rect
            func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * a }
            tracks[i].rect = CGRect(x: mix(old.minX, box.rect.minX), y: mix(old.minY, box.rect.minY),
                                    width: mix(old.width, box.rect.width), height: mix(old.height, box.rect.height))
            tracks[i].score += (box.score - tracks[i].score) * a
            tracks[i].seen = time
            if !tracks[i].visible { tracks[i].rule = box.rule }  // the label never changes on screen
        }
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        tracks.removeAll {
            if motion == nil, $0.seen != time { return true }
            let inside = $0.rect.intersection(frame)
            let leftFrame = $0.seen != time && inside.width * inside.height < $0.rect.width * $0.rect.height * 0.9
            return leftFrame || time - $0.seen > ($0.visible ? s.holdFor : s.showAfter)
        }

        for box in select(candidates, weights) where !tracks.contains(where: { iou($0.rect, box.rect) >= s.sameBox }) {
            tracks.append(Track(id: nextID, rect: box.rect, rule: box.rule, score: box.score, born: time, seen: time))
            nextID += 1
        }

        let ready = tracks.filter { !$0.visible && time - $0.born >= s.showAfter && $0.seen == time && $0.score >= weights.minScore }
        for new in ready.sorted(by: { $0.score > $1.score }) {
            let shown = tracks.filter(\.visible)
            var rivals = shown.filter { iou($0.rect, new.rect) > weights.maxOverlap }
            if rivals.isEmpty, shown.count >= weights.maxBoxes { rivals = [shown.min { $0.score < $1.score }!] }
            if let strongest = rivals.map(\.score).max() {
                guard new.score > strongest + s.replaceMargin else { continue }
            } else if let best = shown.map(\.score).max(), new.score < best - weights.secondBoxMargin { continue }
            tracks.removeAll { track in rivals.contains { $0.id == track.id } }
            tracks[tracks.firstIndex { $0.id == new.id }!].visible = true
        }
        return tracks.filter(\.visible).map { SteadyBox(id: $0.id, rect: $0.rect, rule: $0.rule, score: $0.score) }
    }
}
