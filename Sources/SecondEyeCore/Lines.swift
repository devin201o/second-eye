import CoreGraphics
import Foundation

/// A long straight edge.
struct Line: Sendable {
    let start: CGPoint, end: CGPoint
    /// Share of the image diagonal.
    let length: Double
    /// Share of the line where the edge is really visible.
    let coverage: Double
    /// 0 is horizontal, 90 is vertical, as seen in the picture.
    let degrees: Double
    var strength: Double { length * coverage * coverage }

    /// Part of the line inside `crop`, as shares of its length from the start. nil when outside.
    func part(in crop: CGRect) -> (from: Double, to: Double)? {
        var from = 0.0, to = 1.0
        for (a, d, low, high) in [(start.x, end.x - start.x, crop.minX, crop.maxX), (start.y, end.y - start.y, crop.minY, crop.maxY)] {
            if d == 0 {
                if a < low || a > high { return nil }
                continue
            }
            from = max(from, min((low - a) / d, (high - a) / d))
            to = min(to, max((low - a) / d, (high - a) / d))
        }
        return to > from ? (from, to) : nil
    }
}

/// Where several lines meet, like the end of a road or a hallway.
struct Meeting: Sendable {
    let point: CGPoint
    /// One line per direction.
    let lines: [Line]
    /// Strength of all lines that end here, compared with all tilted lines. Low in clutter,
    /// where some lines always happen to meet.
    let share: Double
}

extension Scene {
    /// Straight edges, strongest first, found with a Hough transform on the 128 x 128 map.
    func findLines(minLength: Double) -> [Line] {
        let n = Map.n, bins = 120, step = 0.012, reach = hypot(aspect, 1), rows = Int(2 * reach / step) + 2
        struct Cell { let x, y, size: Double }
        var byNormal = [[Cell]](repeating: [], count: bins)
        for y in 1..<(n - 1) {
            for x in 1..<(n - 1) {
                let gx = Double(luma[x + 1, y] - luma[x - 1, y]) / aspect, gy = Double(luma[x, y + 1] - luma[x, y - 1])
                let size = hypot(gx, gy)
                guard size > 0.05 else { continue }
                // Full circle: a real edge has the same side brighter along its whole length,
                // chance alignments in clutter do not.
                var normal = atan2(gy, gx)
                if normal < 0 { normal += 2 * .pi }
                byNormal[min(Int(normal / (2 * .pi) * Double(bins)), bins - 1)].append(
                    Cell(x: (Double(x) + 0.5) / Double(n) * aspect, y: (Double(y) + 0.5) / Double(n), size: size))
            }
        }
        var lines: [Line] = []
        for bin in 0..<bins {
            let angle = (Double(bin) + 0.5) / Double(bins) * 2 * .pi, (c, s) = (cos(angle), sin(angle))
            var votes = [Double](repeating: 0, count: rows)
            for b in (bin - 1)...(bin + 1) {
                for cell in byNormal[(b + bins) % bins] { votes[Int((cell.x * c + cell.y * s + reach) / step)] += min(cell.size, 0.3) }
            }
            for _ in 0..<3 {
                let peak = votes.indices.max { votes[$0] < votes[$1] }!
                guard votes[peak] > 1.5 else { break }
                for r in max(0, peak - 2)...min(rows - 1, peak + 2) { votes[r] = 0 }
                let rho = (Double(peak) + 0.5) * step - reach
                var on: [(t: Double, x: Double, y: Double)] = []
                for b in (bin - 4)...(bin + 4) {
                    for cell in byNormal[(b + bins) % bins] where abs(cell.x * c + cell.y * s - rho) < 0.016 {
                        on.append((cell.y * c - cell.x * s, cell.x, cell.y))
                    }
                }
                on.sort { $0.t < $1.t }
                guard on.count > 8 else { continue }
                // Longest stretch without a gap of more than 5% of the height.
                var from = 0, run = 0..<1
                for i in on.indices {
                    if i > 0, on[i].t - on[i - 1].t > 0.05 { from = i }
                    if on[i].t - on[from].t > on[run.upperBound - 1].t - on[run.lowerBound].t { run = from..<(i + 1) }
                }
                let cells = on[run], a = cells.first!.t, b = cells.last!.t, length = (b - a) / reach
                guard length >= minLength else { continue }
                // The bins are 3 degrees wide, so fit the direction to the cells themselves.
                var mx = 0.0, my = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
                for cell in cells { mx += cell.x; my += cell.y }
                mx /= Double(cells.count)
                my /= Double(cells.count)
                for cell in cells {
                    let x = cell.x - mx, y = cell.y - my
                    xx += x * x
                    yy += y * y
                    xy += x * y
                }
                let direction = atan2(2 * xy, xx - yy) / 2, (dx, dy) = (cos(direction) * (b - a) / 2, sin(direction) * (b - a) / 2)
                let filled = Set(cells.map { Int(($0.t - a) / step) }).count
                lines.append(Line(start: CGPoint(x: (mx - dx) / aspect, y: my - dy), end: CGPoint(x: (mx + dx) / aspect, y: my + dy),
                                  length: length, coverage: min(1, Double(filled) / ((b - a) / step + 1)),
                                  degrees: atan2(abs(dy), abs(dx)) * 180 / .pi))
            }
        }
        var kept: [Line] = []
        for line in lines.sorted(by: { $0.strength > $1.strength }) where kept.count < 30 {
            let middle = CGPoint(x: (line.start.x + line.end.x) / 2, y: (line.start.y + line.end.y) / 2)
            if !kept.contains(where: { angle($0, line) < 8 && distance(from: middle, to: $0) < 0.025 }) { kept.append(line) }
        }
        return kept
    }

    /// Distance to the endless line through `line`, in picture heights.
    private func distance(from p: CGPoint, to line: Line) -> Double {
        let dx = (line.end.x - line.start.x) * aspect, dy = line.end.y - line.start.y
        return abs((p.x - line.start.x) * aspect * dy - (p.y - line.start.y) * dx) / hypot(dx, dy)
    }

    private func angle(_ a: Line, _ b: Line) -> Double {
        func direction(_ l: Line) -> Double { atan2(l.end.y - l.start.y, (l.end.x - l.start.x) * aspect) * 180 / .pi }
        let d = abs(direction(a) - direction(b)).truncatingRemainder(dividingBy: 180)
        return min(d, 180 - d)
    }

    /// The point inside the picture where the most line length comes together.
    func findMeeting(_ all: [Line]) -> Meeting? {
        // Level and upright edges cross everywhere in buildings without leading anywhere.
        let lines = all.filter { $0.degrees >= 8 && $0.degrees <= 82 && $0.coverage >= 0.6 }
        let everything = lines.reduce(0) { $0 + $1.strength }
        var best: (Meeting, Double)?
        for i in lines.indices {
            for j in lines.indices where j > i && angle(lines[i], lines[j]) >= 20 {
                let a = lines[i], b = lines[j]
                let (ax, ay) = (a.end.x - a.start.x, a.end.y - a.start.y), (bx, by) = (b.end.x - b.start.x, b.end.y - b.start.y)
                let t = ((b.start.x - a.start.x) * by - (b.start.y - a.start.y) * bx) / (ax * by - ay * bx)
                let p = CGPoint(x: a.start.x + t * ax, y: a.start.y + t * ay)
                guard p.x > 0.05, p.x < 0.95, p.y > 0.05, p.y < 0.95 else { continue }
                let pointing = lines.filter { l in
                    let dx = (l.end.x - l.start.x) * aspect, dy = l.end.y - l.start.y
                    let along = ((p.x - l.start.x) * aspect * dx + (p.y - l.start.y) * dy) / (dx * dx + dy * dy)
                    // Lines that run on through the point cross it, they do not lead to it.
                    return (along < 0.15 || along > 0.85) && distance(from: p, to: l) < 0.03
                }
                guard pointing.count >= 2 else { continue }
                // Lines from the same direction, like both edges of one plank, count once.
                var directions: [Double] = [], total = 0.0, all = 0.0, counted: [Line] = []
                for l in pointing {  // strongest first
                    let d = atan2((l.start.y + l.end.y) / 2 - p.y, ((l.start.x + l.end.x) / 2 - p.x) * aspect) * 180 / .pi
                    all += l.strength
                    if directions.contains(where: { abs($0 - d) < 10 || abs($0 - d) > 350 }) { continue }
                    directions.append(d)
                    counted.append(l)
                    total += l.strength
                }
                guard counted.count >= 2, total > (best?.1 ?? 0) else { continue }
                // All from nearly one side is a bundle, like the folds of a shirt.
                directions.sort()
                let gaps = zip(directions, directions.dropFirst()).map { $1 - $0 } + [directions[0] + 360 - directions.last!]
                guard 360 - gaps.max()! >= 30 else { continue }
                best = (Meeting(point: p, lines: counted, share: all / everything), total)
            }
        }
        return best?.0
    }

    /// Distinct upright edges, longest first. Both sides of one pole count once.
    func findColumns(_ all: [Line], minHeight: Double) -> [Line] {
        func height(_ l: Line) -> Double { abs(l.end.y - l.start.y) }
        func x(_ l: Line) -> Double { (l.start.x + l.end.x) / 2 }
        var kept: [Line] = []
        for l in all.sorted(by: { height($0) > height($1) }) where l.degrees >= 84 && l.coverage >= 0.6 && height(l) >= minHeight {
            if kept.allSatisfy({ abs(x($0) - x(l)) > 0.04 }) { kept.append(l) }
        }
        return kept
    }
}
