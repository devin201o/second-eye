import CoreGraphics
import Testing
@testable import SecondEyeCore

let w = Weights()
let full = CGRect(x: 0, y: 0, width: 1, height: 1)

/// Draws with a top-left origin, like the module's coordinates.
func image(_ width: Int = 800, _ height: Int = 600, gray: CGFloat = 0.5, _ draw: (CGContext) -> Void = { _ in }) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(height))
    c.scaleBy(x: CGFloat(width), y: -CGFloat(height))
    c.setFillColor(gray: gray, alpha: 1)
    c.fill(full)
    draw(c)
    return c.makeImage()!
}

func subject(_ x: Double, _ y: Double, size: Double = 0.2, face: Bool = false) -> Subject {
    Subject(rect: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size), isFace: face, prominence: 1)
}

func horizonImage(y: Double) -> CGImage {
    image(gray: 0.9) { $0.setFillColor(gray: 0.2, alpha: 1); $0.fill(CGRect(x: 0, y: y, width: 1, height: 1 - y)) }
}

@Test func thirdsAndCenterSeparate() {
    let scene = Scene(image: image())
    let third = subject(1 / 3, 2 / 3), middle = subject(0.5, 0.5)
    #expect(thirdsScore(subject: third, crop: full, weights: w) > w.thirdsCap * 0.99)
    #expect(centerScore(subject: third, crop: full, scene: scene, weights: w) < 0.2)
    #expect(thirdsScore(subject: middle, crop: full, weights: w) < 0.2)
    #expect(centerScore(subject: middle, crop: full, scene: scene, weights: w) > 0.5)
}

@Test func symmetryIgnoresPlainGradients() {
    let pillars = Scene(image: image { $0.setFillColor(gray: 0, alpha: 1); $0.fill([CGRect(x: 0.1, y: 0, width: 0.1, height: 1), CGRect(x: 0.8, y: 0, width: 0.1, height: 1)]) })
    let oneSided = Scene(image: image { $0.setFillColor(gray: 0, alpha: 1); $0.fill(CGRect(x: 0.1, y: 0, width: 0.1, height: 1)) })
    #expect(mirrorSymmetry(pillars.luma, full) > 0.9)
    #expect(mirrorSymmetry(oneSided.luma, full) < 0.2)
    #expect(mirrorSymmetry(Scene(image: horizonImage(y: 0.5)).luma, full) == 0)
}

@Test func horizonPrefersLevelOnThirdsOrMiddle() throws {
    func value(_ y: Double, _ tilt: Double?) throws -> Double {
        var scene = Scene(image: horizonImage(y: y))
        scene.horizon = scene.findHorizon(tiltDegrees: tilt, weights: w)
        #expect(abs(try #require(scene.horizon).y - y) < 0.02)
        return try #require(horizonScore(crop: full, scene: scene, weights: w))
    }
    #expect(try value(2 / 3, nil) > 0.9)
    #expect(try value(2 / 3, 8) < 0.1)
    #expect(try value(0.5, nil) > 0.9)
    #expect(try value(0.15, nil) < 0.1)
    #expect(Scene(image: image()).findHorizon(tiltDegrees: nil, weights: w) == nil)
}

@Test func clippedSubjectAndMissingHeadroomCost() {
    let scene = Scene(image: image())
    let whole = cleanEdgesScore(subject: subject(0.5, 0.5), crop: full, scene: scene)
    let clipped = cleanEdgesScore(subject: subject(0.5, 0.5), crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), scene: scene)
    let noHeadroom = cleanEdgesScore(subject: subject(0.5, 0.1, face: true), crop: full, scene: scene)
    #expect(clipped < whole / 2)
    #expect(noHeadroom < whole / 2)
}

@Test func overlapsCollapse() {
    func box(_ x: Double, _ s: Double, _ subject: Int) -> ScoredBox {
        ScoredBox(rect: CGRect(x: x, y: 0, width: 0.4, height: 0.4), rule: .thirds, score: s, placement: [:], prominence: 1, cleanEdges: 1, subject: subject)
    }
    let kept = select([box(0, 0.8, 0), box(0.05, 0.9, 1), box(0.6, 0.85, 2)], w)
    #expect(kept.map(\.score) == [0.9, 0.85])
    #expect(select([box(0, 0.9, 0), box(0.6, 0.7, 1)], w).count == 1, "a much weaker second box is dropped")
}

@Test func cropsStayInsideAndUnderMaxZoom() {
    for size in [(800, 600), (600, 800), (1600, 600)] {
        var scene = Scene(image: image(size.0, size.1))
        scene.subjects = [subject(0.02, 0.02, size: 0.03), subject(0.9, 0.5, size: 0.7)]
        for c in candidates(scene, w).map(\.rect) {
            #expect(full.insetBy(dx: -1e-9, dy: -1e-9).contains(c))
            #expect(1 / max(c.width, c.height) <= w.maxZoom + 1e-9)
        }
    }
}

@Test func offCenterSymmetryWinsAsCenter() {
    // Arch-like pillars, symmetric around x = 0.4.
    let scene = Scene(image: image(gray: 0.8) {
        $0.setFillColor(gray: 0.1, alpha: 1)
        $0.fill([CGRect(x: 0.25, y: 0.3, width: 0.05, height: 0.5), CGRect(x: 0.5, y: 0.3, width: 0.05, height: 0.5)])
        $0.fill(CGRect(x: 0.9, y: 0.1, width: 0.05, height: 0.3))
    })
    let best = findCompositions(in: scene).first
    #expect(best?.rule == .center)
    #expect(abs((best?.rect.midX ?? 0) - 0.4) < 0.03)
}

/// The coffee mug case: one large, centered, lopsided object on a plain background.
@Test func plainCenteredSubjectGetsABox() {
    var scene = Scene(image: image(gray: 0.3) {
        $0.setFillColor(gray: 0.95, alpha: 1)
        $0.fillEllipse(in: CGRect(x: 0.35, y: 0.3, width: 0.3, height: 0.4))
        $0.fill(CGRect(x: 0.22, y: 0.45, width: 0.15, height: 0.08))
    })
    scene.subjects = [Subject(rect: CGRect(x: 0.22, y: 0.3, width: 0.43, height: 0.4), isFace: false, prominence: 0.6)]
    #expect(findCompositions(in: scene).first?.rule == .center)
}

@Test func aimingStraightAtASubjectPrefersCenter() {
    let scene = Scene(image: image())  // plain, so symmetry adds nothing
    func center(_ x: Double) -> Double {
        centerScore(subject: subject(x, 0.5), crop: CGRect(x: x - 0.25, y: 0.25, width: 0.5, height: 0.5), scene: scene, weights: w)
    }
    #expect(center(0.5) > w.thirdsCap)
    #expect(center(0.72) < w.thirdsCap)
}

@Test func blankImageHasNoBoxes() async throws {
    #expect(try await findCompositions(in: image()).isEmpty)
}

/// Guards the Vision coordinate flip, including tile results.
@Test(arguments: [(0.2, 0.2), (0.8, 0.2), (0.25, 0.8), (0.8, 0.75)])
func visionFindsSubjectWhereItIs(x: Double, y: Double) async throws {
    let scene = try await Scene.analyze(image(gray: 0.85) {
        $0.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        $0.fillEllipse(in: CGRect(x: x - 0.06, y: y - 0.08, width: 0.12, height: 0.16))
    })
    let top = try #require(scene.subjects.first)
    #expect(hypot(top.center.x - x, top.center.y - y) < 0.08, "found \(top.rect)")
}

/// A whole person goes first and keeps the face inside, but not other details inside.
@Test func wholeObjectsComeFirst() {
    let person = CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.8)
    let face = CGRect(x: 0.45, y: 0.15, width: 0.1, height: 0.12), bag = CGRect(x: 0.45, y: 0.5, width: 0.1, height: 0.1)
    let scene = Scene(image: image { $0.setFillColor(gray: 0, alpha: 1); $0.fill(person) })
    let subjects = scene.rankSubjects([
        Found(rect: face, isFace: true, heat: 1), Found(rect: bag, isFace: false, heat: 1),
        Found(rect: person, isFace: false, heat: 1, isWhole: true),
    ], weights: w)
    #expect(subjects.map(\.rect) == [person, face])
}

@Test func diagonalNeedsOneLongTiltedLine() throws {
    func scene(_ draw: (CGContext) -> Void) -> Scene {
        var s = Scene(image: image(gray: 0.8, draw))
        s.findLineRules(weights: w)
        return s
    }
    func slope(_ c: CGContext, _ left: Double, _ right: Double) {  // dark below a line from side to side
        c.setFillColor(gray: 0.2, alpha: 1)
        c.addLines(between: [CGPoint(x: 0, y: left), CGPoint(x: 1, y: right), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)])
        c.fillPath()
    }
    let tilted = scene { slope($0, 0.8, 0.2) }, line = try #require(tilted.line)
    #expect(abs(min(line.start.y, line.end.y) - 0.2) < 0.06 && abs(max(line.start.y, line.end.y) - 0.8) < 0.06)
    #expect(try #require(diagonalScore(crop: full, scene: tilted, weights: w)) > w.diagonalCap * 0.95)
    // The line does not reach this corner.
    #expect(diagonalScore(crop: CGRect(x: 0, y: 0, width: 0.3, height: 0.3), scene: tilted, weights: w) == nil)
    #expect(scene { slope($0, 0.5, 0.5) }.line == nil)
    #expect(scene { slope($0, 0.55, 0.45) }.line == nil)  // a crooked horizon
    #expect(scene { _ in }.line == nil)
}

/// Draws dark wedges or bars on a light background and finds the lines in them.
private func lineScene(_ shapes: [[CGPoint]]) -> Scene {
    var s = Scene(image: image(gray: 0.8) { c in
        c.setFillColor(gray: 0.2, alpha: 1)
        for shape in shapes { c.addLines(between: shape); c.fillPath() }
    })
    s.findLineRules(weights: w)
    return s
}

@Test func leadingLinesMeetInsideTheCrop() throws {
    // A road and a ceiling, both ending at the same point.
    let end = CGPoint(x: 0.5, y: 0.45)
    let hallway = lineScene([[end, CGPoint(x: 0.1, y: 1), CGPoint(x: 0.9, y: 1)], [end, CGPoint(x: 0.1, y: 0), CGPoint(x: 0.9, y: 0)]])
    let meeting = try #require(hallway.meeting)
    #expect(hypot(meeting.point.x - end.x, meeting.point.y - end.y) < 0.05)
    #expect(try #require(leadingScore(crop: full, scene: hallway, weights: w)) > w.leadingCap * 0.9)
    #expect(leadingScore(crop: CGRect(x: 0, y: 0.6, width: 0.4, height: 0.4), scene: hallway, weights: w) == nil)
    // Two rails on their own also lead somewhere, and win over the horizon behind them.
    let rails = lineScene([[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 0.35), CGPoint(x: 0, y: 0.35)],
                           [CGPoint(x: 0.39, y: 0.36), CGPoint(x: 0.2, y: 1), CGPoint(x: 0.26, y: 1)],
                           [CGPoint(x: 0.41, y: 0.36), CGPoint(x: 0.84, y: 1), CGPoint(x: 0.9, y: 1)]])
    #expect(findCompositions(in: rails).first?.rule == .leading)
}

@Test func verticalsNeedTwoTallUprightEdges() throws {
    func bar(_ x: Double, lean: Double = 0, top: Double = 0.05) -> [CGPoint] {
        [CGPoint(x: x + lean, y: top), CGPoint(x: x + lean + 0.1, y: top), CGPoint(x: x + 0.1, y: 0.95), CGPoint(x: x, y: 0.95)]
    }
    #expect(try #require(verticalScore(crop: full, scene: lineScene([bar(0.2), bar(0.6)]), weights: w)) > w.verticalCap * 0.95)
    #expect(verticalScore(crop: full, scene: lineScene([bar(0.2, lean: 0.2), bar(0.6, lean: 0.2)]), weights: w) == nil)
    #expect(verticalScore(crop: full, scene: lineScene([bar(0.2, top: 0.75), bar(0.6, top: 0.75)]), weights: w) == nil)
}
