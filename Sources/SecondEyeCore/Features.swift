import CoreGraphics
import Foundation
import Vision

// All rects and points in this module are normalized (0...1) with a TOP-LEFT origin.
// Vision uses bottom-left, so every Vision rect is flipped once, here.

/// Square grid of values covering the whole image, row 0 at the top.
struct Map: Sendable {
    static let n = 128
    var v = [Float](repeating: 0, count: n * n)

    subscript(x: Int, y: Int) -> Float {
        get { v[y * Map.n + x] }
        set { v[y * Map.n + x] = newValue }
    }

    /// Cell ranges covered by a normalized rect. Never empty.
    static func cells(_ r: CGRect) -> (x: Range<Int>, y: Range<Int>) {
        func range(_ lo: CGFloat, _ hi: CGFloat) -> Range<Int> {
            let a = min(max(Int((lo * CGFloat(n)).rounded()), 0), n - 1)
            return a..<min(max(Int((hi * CGFloat(n)).rounded()), a + 1), n)
        }
        return (range(r.minX, r.maxX), range(r.minY, r.maxY))
    }

    /// Mean inside `rect`, ignoring cells that fall inside `hole`.
    func mean(in rect: CGRect, excluding hole: CGRect? = nil) -> Double {
        let c = Map.cells(rect), h = hole.map(Map.cells)
        var sum: Float = 0, count = 0
        for y in c.y {
            for x in c.x {
                if let h, h.x.contains(x), h.y.contains(y) { continue }
                sum += self[x, y]
                count += 1
            }
        }
        return count == 0 ? 0 : Double(sum) / Double(count)
    }
}

extension Map {
    init(heatMap: CGImage) {
        let n = Map.n
        var bytes = [UInt8](repeating: 0, count: n * n)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.draw(heatMap, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        v = bytes.map { Float($0) / 255 }
    }

    func peak(in r: CGRect) -> Double {
        let c = Map.cells(r)
        return Double(c.y.flatMap { y in c.x.map { self[$0, y] } }.max() ?? 0)
    }

    /// Up to two hot spots: the connected area above 60% of each peak.
    func blobs() -> [Blob] {
        let n = Map.n
        var rest = self, result: [Blob] = []
        for _ in 0..<2 {
            let start = rest.v.indices.max { rest.v[$0] < rest.v[$1] }!, peak = rest.v[start]
            if peak < 0.1 || Double(peak) < (result.first?.peak ?? 0) * 0.5 { break }
            // Clear down to 30% so the slope of this peak is not found again as a new one.
            var stack = [start], seen = [start], visited = [Bool](repeating: false, count: n * n)
            visited[start] = true
            var x0 = n, x1 = 0, y0 = n, y1 = 0
            while let i = stack.popLast() {
                let x = i % n, y = i / n
                if rest.v[i] >= peak * 0.6 { (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y)) }
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && nx < n && ny >= 0 && ny < n {
                    let j = ny * n + nx
                    if rest.v[j] >= peak * 0.3, !visited[j] {
                        visited[j] = true
                        seen.append(j)
                        stack.append(j)
                    }
                }
            }
            for i in seen { rest.v[i] = 0 }
            let size = CGFloat(n)
            result.append(Blob(rect: CGRect(x: CGFloat(x0) / size, y: CGFloat(y0) / size,
                                  width: CGFloat(x1 - x0 + 1) / size, height: CGFloat(y1 - y0 + 1) / size), peak: Double(peak)))
        }
        return result
    }
}

/// A hot spot in an attention heat map.
struct Blob: Sendable {
    let rect: CGRect
    let peak: Double
}

/// A possible subject before ranking.
struct Found {
    let rect: CGRect
    let isFace: Bool
    let heat: Double
    /// A complete object from the foreground mask, not only its most striking part.
    var isWhole = false
}

public struct Subject: Sendable {
    public let rect: CGRect
    public let isFace: Bool
    /// 0...1, how clearly the subject stands out from what surrounds it.
    public let prominence: Double
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}

struct Horizon: Sendable {
    let y: Double
    /// nil when Vision reports nothing, which also happens for level horizons.
    let tiltDegrees: Double?
}

/// Everything the rules need to know about one image.
public struct Scene: Sendable {
    /// Pixel width / height.
    let aspect: Double
    let rgb: [Map]
    let luma: Map
    let edge: Map
    public internal(set) var subjects: [Subject] = []
    var horizon: Horizon?
    /// Main tilted line.
    var line: Line?
    var meeting: Meeting?
    var columns: [Line] = []
    /// How far the picture moved since the previous live frame. nil when unknown.
    public internal(set) var motion: CGVector?
    /// Hot spots per tile, in image coordinates.
    var tileBlobs = [[Blob]](repeating: [], count: Scene.tiles.count)

    /// Boxes around complete foreground objects.
    var wholes: [CGRect] = []
    /// Set when the foreground mask failed, so whole objects may be missing or old.
    public internal(set) var maskError: String?

    /// Top-left corners of the half-size tiles: four quadrants and the center.
    static let tiles: [(x: Double, y: Double)] = [(0, 0), (0.5, 0), (0, 0.5), (0.5, 0.5), (0.25, 0.25)]

    init(image: CGImage) {
        aspect = Double(image.width) / Double(image.height)
        let n = Map.n
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        var channels = [Map(), Map(), Map()], luma = Map(), edge = Map()
        for i in 0..<(n * n) {
            for c in 0..<3 { channels[c].v[i] = Float(bytes[i * 4 + c]) / 255 }
            luma.v[i] = 0.299 * channels[0].v[i] + 0.587 * channels[1].v[i] + 0.114 * channels[2].v[i]
        }
        for y in 0..<n {
            for x in 0..<n {
                let dx = luma[min(x + 1, n - 1), y] - luma[max(x - 1, 0), y]
                let dy = luma[x, min(y + 1, n - 1)] - luma[x, max(y - 1, 0)]
                edge[x, y] = (dx * dx + dy * dy).squareRoot()
            }
        }
        (rgb, self.luma, self.edge) = (channels, luma, edge)
    }

    /// Runs Vision on the whole image and fills in subjects and horizon.
    public static func analyze(_ image: CGImage, weights: Weights = Weights()) async throws -> Scene {
        try await analyze(image, weights: weights, scanning: Array(tiles.indices), masking: true, after: nil)
    }

    /// Scans only some tiles, and the foreground mask only if `masking`. The rest comes from
    /// the previous frame.
    static func analyze(_ image: CGImage, weights: Weights, scanning: [Int], masking: Bool, after previous: Scene?) async throws -> Scene {
        var scene = Scene(image: image)
        if let previous {
            scene.motion = scene.luma.motion(since: previous.luma)
            let move = scene.motion ?? .zero
            scene.tileBlobs = previous.tileBlobs.map { $0.map { Blob(rect: $0.rect.offsetBy(dx: move.dx, dy: move.dy), peak: $0.peak) } }
            scene.wholes = previous.wholes.map { $0.offsetBy(dx: move.dx, dy: move.dy) }
        }
        let handler = ImageRequestHandler(image)
        let (faces, attention, objects, horizon) = try await handler.perform(
            DetectFaceRectanglesRequest(), GenerateAttentionBasedSaliencyImageRequest(),
            GenerateObjectnessBasedSaliencyImageRequest(), DetectHorizonRequest())
        if masking {
            do {
                scene.wholes = try wholeBoxes(in: image, maxArea: weights.maxWholeArea)
            } catch {
                // The live view can go on with the previous boxes, but callers must be able to tell.
                scene.maskError = "\(error)"
            }
        }

        // Vision's own attention boxes are very loose, so subjects come from heat map peaks.
        let heat = try Map(heatMap: attention.heatMap.cgImage)
        var found: [Found] = faces.map {
            let r = flip($0.boundingBox.cgRect)
            return Found(rect: r, isFace: true, heat: heat.peak(in: r))
        }
        found += objects.salientObjects.map {
            let r = flip($0.boundingBox.cgRect)
            return Found(rect: scene.tighten(r), isFace: false, heat: heat.peak(in: r))
        }
        found += scene.wholes.map { Found(rect: $0, isFace: false, heat: heat.peak(in: $0), isWhole: true) }
        found += heat.blobs().map { Found(rect: scene.tighten($0.rect), isFace: false, heat: $0.peak) }

        // One attention pass favors the main subject. Small subjects elsewhere only show
        // up when parts of the image are looked at separately. Tile results are relative
        // to the tile, not to the image.
        for index in scanning {
            let (x, y) = tiles[index]
            var request = GenerateAttentionBasedSaliencyImageRequest()
            request.regionOfInterest = NormalizedRect(x: x, y: 0.5 - y, width: 0.5, height: 0.5)
            let tile = try Map(heatMap: await handler.perform(request).heatMap.cgImage)
            scene.tileBlobs[index] = tile.blobs().map {
                Blob(rect: CGRect(x: x + $0.rect.minX / 2, y: y + $0.rect.minY / 2,
                                  width: $0.rect.width / 2, height: $0.rect.height / 2), peak: $0.peak)
            }
        }
        // Remembered tiles are tightened again, so contrast always comes from the current frame.
        found += scene.tileBlobs.joined().map { Found(rect: scene.tighten($0.rect), isFace: false, heat: $0.peak) }
        scene.subjects = scene.rankSubjects(found, weights: weights)
        scene.horizon = scene.findHorizon(
            tiltDegrees: horizon?.angle.converted(to: .degrees).value, weights: weights)
        scene.findLineRules(weights: weights)
        return scene
    }

    /// Boxes around the largest complete objects, plus one around all of them together, so a
    /// group of people also counts as one subject. Anything filling the view is a surface.
    /// Uses Vision's older interface: the Swift one (`GenerateForegroundInstanceMaskRequest`)
    /// worked for an hour on macOS 27.0.1, then failed every time with `requestCancelled`.
    private static func wholeBoxes(in image: CGImage, maxArea: Double) throws -> [CGRect] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let mask = request.results?.first else { return [] }
        let all = mask.allInstances
        let boxes = try ([all] + (all.count > 1 ? all.map { IndexSet(integer: $0) } : [])).compactMap { try bounds(mask.generateMask(forInstances: $0)) }
        return Array(boxes.filter { $0.width * $0.height <= maxArea }.sorted { $0.width * $0.height > $1.width * $1.height }.prefix(3))
    }

    /// Box around the pixels above 0.5 in a one-channel float mask.
    private static func bounds(_ mask: CVPixelBuffer) -> CGRect? {
        precondition(CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float)
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask), stride = CVPixelBufferGetBytesPerRow(mask)
        let base = CVPixelBufferGetBaseAddress(mask)!
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            let row = (base + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<w where row[x] > 0.5 { (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y)) }
        }
        guard x1 >= 0 else { return nil }
        return CGRect(x: CGFloat(x0) / CGFloat(w), y: CGFloat(y0) / CGFloat(h),
                      width: CGFloat(x1 - x0 + 1) / CGFloat(w), height: CGFloat(y1 - y0 + 1) / CGFloat(h))
    }

    private static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    /// Heat map regions are blurry and extend past the subject. Shrinks to the
    /// part holding the middle 90% of the detail in each direction.
    func tighten(_ r: CGRect) -> CGRect {
        let c = Map.cells(r)
        func middle(_ sums: [Float], from start: Int) -> (CGFloat, CGFloat)? {
            let total = sums.reduce(0, +)
            guard total > 0 else { return nil }
            var running: Float = 0, lo: Int?, hi = sums.count
            for (i, s) in sums.enumerated() {
                running += s
                if lo == nil, running >= total * 0.05 { lo = i }
                if running >= total * 0.95 { hi = i + 1; break }
            }
            return (CGFloat(start + lo!) / CGFloat(Map.n), CGFloat(start + hi) / CGFloat(Map.n))
        }
        let columns = c.x.map { x in c.y.reduce(Float(0)) { $0 + edge[x, $1] } }
        let rows = c.y.map { y in c.x.reduce(Float(0)) { $0 + edge[$1, y] } }
        guard let x = middle(columns, from: c.x.lowerBound), let y = middle(rows, from: c.y.lowerBound) else { return r }
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }

    /// Scores prominence, drops weak and duplicate regions, keeps the strongest few.
    /// Complete objects go first: people mean the whole person or car, not its most striking part.
    /// Faces inside them stay, because a face is a good subject for a closer crop.
    func rankSubjects(_ found: [Found], weights w: Weights) -> [Subject] {
        func ranked(_ some: [Found]) -> [Subject] {
            some.map { Subject(rect: $0.rect, isFace: $0.isFace,
                               prominence: max(prominence(of: $0.rect, heat: $0.heat, weights: w), $0.isFace ? w.faceProminence : 0)) }
                .filter { $0.prominence >= w.minProminence }
                .sorted { $0.prominence > $1.prominence }
        }
        var kept: [Subject] = []
        for s in ranked(found.filter(\.isWhole)) where !kept.contains(where: { iou($0.rect, s.rect) > 0.3 || $0.rect.contains(s.center) }) {
            kept.append(s)
        }
        let wholes = kept.count
        for s in ranked(found.filter { !$0.isWhole }) where !kept.enumerated().contains(where: { i, k in
            iou(k.rect, s.rect) > 0.3 || (k.rect.contains(s.center) && !(s.isFace && i < wholes))
        }) {
            kept.append(s)
        }
        return Array(kept.prefix(w.maxSubjects))
    }

    /// Attention heat, plus color and detail contrast with the ring around the region.
    func prominence(of r: CGRect, heat: Double, weights w: Weights) -> Double {
        let attention = (heat - w.heatRange.lowerBound) / (w.heatRange.upperBound - w.heatRange.lowerBound)
        let ring = r.insetBy(dx: -r.width * 0.4, dy: -r.height * 0.4)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = rgb.map { $0.mean(in: r) - $0.mean(in: ring, excluding: r) }
            .reduce(0) { $0 + $1 * $1 }.squareRoot()
        let inside = edge.mean(in: r), outside = edge.mean(in: ring, excluding: r)
        let detail = (inside - outside) / (inside + outside + 0.02)
        return 0.4 * unit(attention) + 0.3 * unit(color / 0.25) + 0.3 * unit(detail / 0.5)
    }

    mutating func findLineRules(weights w: Weights) {
        let lines = findLines(minLength: 0.12)
        // Flatter lines are mostly crooked horizons, steeper ones verticals or chance alignments.
        line = lines.first { $0.length >= w.lineMinLength && $0.degrees >= 15 && $0.degrees <= 65 }
        meeting = findMeeting(lines)
        columns = findColumns(lines, minHeight: w.columnMinHeight)
    }

    /// A horizon is a row where brightness changes the same way across most of the width.
    func findHorizon(tiltDegrees: Double?, weights w: Weights) -> Horizon? {
        let n = Map.n
        func step(_ x: Int, _ y: Int) -> Float { luma[x, y + 2] - luma[x, y - 2] }
        let rows = (2..<(n - 2)).map { y in
            abs((0..<n).reduce(Float(0)) { $0 + step($1, y) }) / Float(n)
        }
        let peak = rows.max()!, y = rows.firstIndex(of: peak)! + 2
        let mean = rows.reduce(0, +) / Float(rows.count)
        let sum = (0..<n).reduce(Float(0)) { $0 + step($1, y) }
        let agreeing = (0..<n).filter { step($0, y) * sum > 0 && abs(step($0, y)) > 0.02 }.count
        guard Double(peak) >= w.horizonMinStep, Double(peak / mean) >= w.horizonPeakToMean,
              Double(agreeing) / Double(n) >= w.horizonCoverage else { return nil }
        return Horizon(y: (Double(y) + 0.5) / Double(n), tiltDegrees: tiltDegrees)
    }
}

/// For live video: each frame does one slow job, either one of the five tiles or the foreground
/// mask. Doing both made the iPhone 17 take 120 ms per frame. A tile is at most ten frames old.
public actor LiveAnalyzer {
    private var previous: Scene?
    private var next = 0
    private let weights: Weights

    public init(weights: Weights = Weights()) { self.weights = weights }

    public func analyze(_ image: CGImage) async throws -> Scene {
        let aspect = Double(image.width) / Double(image.height)
        if let previous, abs(previous.aspect - aspect) > 0.01 { self.previous = nil }  // phone was rotated
        let scene = try await Scene.analyze(image, weights: weights, scanning: next % 2 == 1 ? [next / 2] : [], masking: next % 2 == 0, after: previous)
        next = (next + 1) % (Scene.tiles.count * 2)
        previous = scene
        return scene
    }
}

func unit(_ x: Double) -> Double { min(max(x, 0), 1) }

func iou(_ a: CGRect, _ b: CGRect) -> Double {
    let i = a.intersection(b)
    guard !i.isNull else { return 0 }
    let overlap = i.width * i.height
    return overlap / (a.width * a.height + b.width * b.height - overlap)
}
