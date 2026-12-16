import CoreGraphics
import Foundation

extension Map {
    /// Averages blocks of `size` cells. Returns a row-major grid of (n / size)² values.
    private func shrunk(by size: Int) -> [Float] {
        let m = Map.n / size
        var out = [Float](repeating: 0, count: m * m)
        for y in 0..<(m * size) { for x in 0..<(m * size) { out[y / size * m + x / size] += self[x, y] } }
        return out.map { $0 / Float(size * size) }
    }

    /// How far the picture moved since `previous`, in normalized units, or nil when the two
    /// frames don't match (fast movement or a new scene). Finds shifts up to about 20%.
    func motion(since previous: Map) -> CGVector? {
        /// Mean difference when `a` is the old frame moved by (dx, dy).
        func difference(_ a: [Float], _ b: [Float], _ m: Int, _ dx: Int, _ dy: Int, step: Int) -> Float {
            var sum: Float = 0, count: Float = 0
            for y in stride(from: max(0, dy), to: min(m, m + dy), by: step) {
                for x in stride(from: max(0, dx), to: min(m, m + dx), by: step) {
                    sum += abs(b[y * m + x] - a[(y - dy) * m + x - dx])
                    count += 1
                }
            }
            return sum / count
        }
        func search(_ a: [Float], _ b: [Float], _ m: Int, around c: (Int, Int), radius: Int, step: Int) -> (x: Int, y: Int, value: Float) {
            var best = (x: c.0, y: c.1, value: difference(a, b, m, c.0, c.1, step: step))
            for dy in (c.1 - radius)...(c.1 + radius) {
                for dx in (c.0 - radius)...(c.0 + radius) {
                    let value = difference(a, b, m, dx, dy, step: step)
                    if value < best.value { best = (dx, dy, value) }
                }
            }
            return best
        }
        let size = 4, m = Map.n / size
        let coarse = search(previous.shrunk(by: size), shrunk(by: size), m, around: (0, 0), radius: 6, step: 1)
        let fine = search(previous.v, v, Map.n, around: (coarse.x * size, coarse.y * size), radius: 3, step: 2)
        let still = difference(previous.v, v, Map.n, 0, 0, step: 2)
        // A small difference, or one much smaller than without moving, means a real match.
        guard fine.value < 0.03 || fine.value < still * 0.6 else { return nil }
        // Ignore tiny gains, so noise on a still scene does not move the boxes.
        guard fine.value < still * 0.9 else { return .zero }
        return CGVector(dx: CGFloat(fine.x) / CGFloat(Map.n), dy: CGFloat(fine.y) / CGFloat(Map.n))
    }
}
