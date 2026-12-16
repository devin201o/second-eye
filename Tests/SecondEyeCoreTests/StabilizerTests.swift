import CoreGraphics
import Testing
@testable import SecondEyeCore

private func box(_ x: Double, _ score: Double, size: Double = 0.4) -> ScoredBox {
    ScoredBox(rect: CGRect(x: x, y: 0.2, width: size, height: size), rule: .thirds, score: score,
              placement: [:], prominence: 1, cleanEdges: 1, subject: nil)
}

/// Feeds frames at 7 fps and returns the visible boxes after each one.
private func run(_ frames: [[ScoredBox]]) -> [[SteadyBox]] {
    var stabilizer = Stabilizer()
    return frames.enumerated().map { stabilizer.update($1, at: Double($0) / 7) }
}

@Test func oneFrameFlashNeverShows() {
    let most = run([[box(0.1, 0.9)]] + Array(repeating: [], count: 10)).map(\.count).max()
    #expect(most == 0)
}

@Test func blinkingAndShakingInputGivesOneSteadyBox() {
    // Missing every third frame, score crossing the threshold, position jittering.
    let frames = (0..<40).map { i in i % 3 == 2 ? [] : [box(0.1 + (i % 2 == 0 ? 0.02 : -0.02), i % 4 == 0 ? 0.5 : 0.7)] }
    let shown = run(frames).dropFirst(8)
    #expect(Set(shown.map(\.count)) == [1])
    #expect(Set(shown.flatMap { $0.map(\.id) }).count == 1)
    let xs = shown.dropFirst(5).map { $0[0].rect.minX }
    #expect(xs.max()! - xs.min()! < 0.02)
}

@Test func boxLeavesWhenTheSceneChanges() {
    let shown = run(Array(repeating: [box(0.1, 0.8)], count: 10) + Array(repeating: [], count: 10))
    #expect(shown[9].count == 1)
    #expect(shown.last!.isEmpty)
}

@Test func onlyAClearlyBetterBoxReplacesAnOverlappingOne() {
    let first = Array(repeating: [box(0.1, 0.7)], count: 8)
    #expect(run(first + Array(repeating: [box(0.1, 0.7), box(0.32, 0.75)], count: 10)).last!.map(\.id) == [0])
    let better = run(first + Array(repeating: [box(0.1, 0.7), box(0.32, 0.95)], count: 10)).last!
    #expect(better.count == 1 && abs(better[0].rect.minX - 0.32) < 0.01)
}

private func dots(shiftedBy dx: Double, _ dy: Double) -> Scene {
    Scene(image: image(gray: 0.7) { c in
        for (i, p) in [(0.3, 0.3), (0.55, 0.4), (0.4, 0.65), (0.7, 0.7)].enumerated() {
            c.setFillColor(gray: 0.1 + 0.1 * CGFloat(i), alpha: 1)
            c.fill(CGRect(x: p.0 + dx, y: p.1 + dy, width: 0.08 + 0.02 * Double(i), height: 0.1))
        }
    })
}

@Test(arguments: [(0.0, 0.0), (0.05, 0.0), (-0.12, 0.04), (0.0, -0.15)])
func motionIsMeasured(dx: Double, dy: Double) throws {
    let motion = try #require(dots(shiftedBy: dx, dy).luma.motion(since: dots(shiftedBy: 0, 0).luma))
    #expect(abs(motion.dx - dx) < 0.012 && abs(motion.dy - dy) < 0.012, "\(motion)")
}

@Test func boxTravelsWithTheSceneAndLeavesWithIt() {
    var stabilizer = Stabilizer()
    for i in 0..<5 { _ = stabilizer.update([box(0.3, 0.8)], at: Double(i) / 5) }
    // No support from the scorer, only camera movement.
    let moved = stabilizer.update([], at: 1.0, motion: CGVector(dx: -0.1, dy: 0))
    #expect(moved.count == 1 && abs(moved[0].rect.minX - 0.2) < 0.001)
    #expect(stabilizer.update([], at: 1.2, motion: CGVector(dx: -0.3, dy: 0)).isEmpty)
}

@Test func boxLeavesAtOnceOnAbruptMovement() {
    var stabilizer = Stabilizer()
    for i in 0..<5 { _ = stabilizer.update([box(0.3, 0.8)], at: Double(i) / 5) }
    #expect(stabilizer.update([], at: 1.0, motion: nil).isEmpty)
}
