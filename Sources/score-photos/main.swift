import CoreText
import Foundation
import ImageIO
import SecondEyeCore
import UniformTypeIdentifiers

// Usage: swift run -c release score-photos <photo folder> <output folder>
//        swift run -c release score-photos --whole <photo folder>   (tab-separated scores of each photo as framed)
//        swift run -c release score-photos --crops <photo folder>   (same for crops on stdin: file x y width height, normalized)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func load(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,  // applies EXIF rotation
        kCGImageSourceThumbnailMaxPixelSize: 2048,
    ] as CFDictionary)
}

/// Stops on a failed foreground mask: results without it would look valid but be wrong.
func analyzed(_ image: CGImage) async throws -> Scene {
    let scene = try await Scene.analyze(image)
    if let error = scene.maskError { fail("Foreground mask failed: \(error)") }
    return scene
}

func annotate(_ image: CGImage, _ scene: Scene, _ boxes: [ScoredBox]) -> CGImage {
    let w = CGFloat(image.width), h = CGFloat(image.height), unit = max(w, h) / 400
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    func pixels(_ r: CGRect) -> CGRect {  // top-left normalized to bottom-left pixels
        CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h)
    }

    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.8))
    context.setLineWidth(unit * 0.6)
    context.setLineDash(phase: 0, lengths: [unit * 3, unit * 2])
    for s in scene.subjects { context.stroke(pixels(s.rect)) }
    context.setLineDash(phase: 0, lengths: [])

    let colors = [CGColor(red: 1, green: 0.8, blue: 0, alpha: 1), CGColor(red: 0, green: 0.9, blue: 1, alpha: 1)]
    for (i, box) in boxes.enumerated() {
        let r = pixels(box.rect).insetBy(dx: unit, dy: unit), color = colors[i % colors.count]
        context.setStrokeColor(color)
        context.setLineWidth(unit * 1.5)
        context.stroke(r)
        let label = String(format: "%@ %.2f, %.1fx", box.rule.rawValue, box.score, box.zoom)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, unit * 10, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]))
        context.setFillColor(color)
        context.fill(CGRect(x: r.minX, y: r.maxY - unit * 14, width: CTLineGetTypographicBounds(line, nil, nil, nil) + unit * 6, height: unit * 14))
        context.textPosition = CGPoint(x: r.minX + unit * 3, y: r.maxY - unit * 10.5)
        CTLineDraw(line, context)
    }
    return context.makeImage()!
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("Usage: score-photos <photo folder> <output folder>\n       score-photos --whole|--crops <photo folder>") }
let wholeOnly = arguments[1] == "--whole", cropsOnly = arguments[1] == "--crops"
let input = URL(fileURLWithPath: arguments[wholeOnly || cropsOnly ? 2 : 1]), output = URL(fileURLWithPath: arguments[2])
guard wholeOnly || cropsOnly || input.standardizedFileURL != output.standardizedFileURL else { fail("Output folder must differ from the photo folder.") }
guard let files = try? FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil) else {
    fail("Cannot read folder: \(input.path)")
}
let photos = files.filter { ["heic", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !photos.isEmpty else { fail("No HEIC, JPG or PNG photos in \(input.path)") }
if cropsOnly {
    var crops: [String: [CGRect]] = [:]
    while let line = readLine() {
        let part = line.split(separator: " ")
        crops[String(part[0]), default: []].append(
            CGRect(x: Double(part[1])!, y: Double(part[2])!, width: Double(part[3])!, height: Double(part[4])!))
    }
    print((["file", "label", "score"] + Rule.allCases.map(\.rawValue) + ["clean", "prominence"]).joined(separator: "\t"))
    for url in photos {
        guard let rects = crops[url.lastPathComponent] else { continue }
        guard let image = load(url) else { fail("Cannot read \(url.path)") }
        let scene = try await analyzed(image)
        for rect in rects {
            let options = scored(rect, in: scene), best = options[0]
            let rules = Rule.allCases.map { r in options.compactMap { $0.placement[r] }.max() ?? -1 }
            print(([url.lastPathComponent, best.rule.rawValue] + ([best.score] + rules + [best.cleanEdges, best.prominence ?? -1])
                .map { String(format: "%.3f", $0) }).joined(separator: "\t"))
        }
    }
    exit(0)
}
if wholeOnly {
    print((["file", "label", "score"] + Rule.allCases.map(\.rawValue) + ["clean", "searchBoxes", "width", "height", "subjects"]).joined(separator: "\t"))
    for url in photos {
        guard let image = load(url) else { fail("Cannot read \(url.path)") }
        let scene = try await analyzed(image)
        let frames = scored(in: scene), best = frames[0]
        // Best placement each rule reaches with any subject; -1 when the rule does not apply.
        let rules = Rule.allCases.map { r in frames.compactMap { $0.placement[r] }.max() ?? -1 }
        print(([url.lastPathComponent, best.rule.rawValue] + ([best.score] + rules + [best.cleanEdges]).map { String(format: "%.3f", $0) }
            + [findCompositions(in: scene).map(\.rule.rawValue).joined(separator: ","), "\(image.width)", "\(image.height)",
               scene.subjects.map { String(format: "%.3f,%.3f,%.3f,%.3f", $0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height) }
                   .joined(separator: ";")]).joined(separator: "\t"))
    }
    exit(0)
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

for url in photos {
    guard let image = load(url) else { print("\(url.lastPathComponent): cannot read, skipped"); continue }
    do {
        let start = ContinuousClock.now
        let scene = try await analyzed(image)
        let boxes = findCompositions(in: scene)
        let elapsed = (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))
        print("\(url.lastPathComponent)  [\(elapsed), \(scene.subjects.count) subjects, \(boxes.count) boxes]")
        for b in boxes {
            let rules = Rule.allCases.compactMap { r in b.placement[r].map { String(format: "%@ %.2f", r.rawValue, $0) } }
            print(String(format: "  %@ %.2f at %.1fx | ", b.rule.rawValue, b.score, b.zoom) + rules.joined(separator: ", ")
                + String(format: " | clean %.2f", b.cleanEdges) + (b.prominence.map { String(format: ", prominence %.2f", $0) } ?? ""))
        }
        let target = output.appendingPathComponent(url.lastPathComponent + ".jpg")
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            print("  cannot write \(target.path)"); continue
        }
        CGImageDestinationAddImage(destination, annotate(image, scene, boxes), nil)
        if !CGImageDestinationFinalize(destination) { print("  cannot write \(target.path)") }
    } catch {
        print("\(url.lastPathComponent): Vision failed: \(error)")
    }
}
