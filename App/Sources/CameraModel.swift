import AVFoundation
import ImageIO
import Observation
import Photos
import QuartzCore
import SecondEyeCore

@MainActor @Observable
final class CameraModel {
    enum Status { case starting, running, denied, noCamera }

    private(set) var status = Status.starting
    private(set) var isSaving = false
    /// Goes up with every photo taken, for the shutter flash and haptics.
    private(set) var shots = 0
    private(set) var notice: String?
    private(set) var boxes: [SteadyBox] = []
    private(set) var subjects: [Subject] = []
    /// Width / height of the analyzed frame, as shown on screen.
    private(set) var aspect = 3.0 / 4
    /// Time spent analyzing one frame, averaged over recent frames.
    private(set) var milliseconds = 0.0
    private(set) var heat = ProcessInfo.ThermalState.nominal

    @ObservationIgnored private var stabilizer = Stabilizer()
    @ObservationIgnored private var log = (frames: 0, changes: 0, since: 0.0)

    @ObservationIgnored private(set) lazy var camera = Camera { [weak self, analyzer = LiveAnalyzer()] image in
        let start = ContinuousClock.now
        guard let scene = try? await analyzer.analyze(image) else { return }
        if let error = scene.maskError { print("SecondEye: foreground mask failed: \(error)") }
        let candidates = scoredCandidates(in: scene)
        let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
        await self?.show(candidates, scene.subjects, motion: scene.motion, aspect: Double(image.width) / Double(image.height), milliseconds: elapsed)
    }

    func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else { status = .denied; return }
        do {
            try await camera.start()
            status = .running
        } catch { status = .noCamera }
    }

    func stop() {
        camera.stop()
        (boxes, subjects, stabilizer) = ([], [], Stabilizer())
    }

    /// Saves the full photo, or only `box` cut out of it.
    func takePhoto(of box: SteadyBox? = nil) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            return notify("Allow Photos access for Second Eye in Settings to save photos.")
        }
        // A box refers to the picture on screen. With rotation lock on, that can differ from
        // how the phone is held, so the crop is turned upright afterwards.
        let held = camera.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
        let screen = camera.rotation?.videoRotationAngleForHorizonLevelPreview ?? held
        do {
            shots += 1
            let photo = try await camera.takePhoto(angle: box == nil ? held : screen)
            let saved: (data: Data, width: Int, height: Int)
            if let box {
                let turned = (Int(held - screen) % 360 + 360) % 360
                saved = try await Task.detached { try cropPhoto(photo, to: box.rect, turned: turned) }.value
            } else {
                saved = (photo, 0, 0)
            }
            try await Self.addToLibrary(saved.data)
            let pixels = box == nil ? Self.pixels(photo) : (saved.width, saved.height)
            let size = String(format: "%.0f MP", Double(pixels.0 * pixels.1) / 1_000_000)
            notify(box.map { String(format: "Saved %@ %.1fx, %@", $0.rule.rawValue, $0.zoom, size) } ?? "Saved full photo, \(size)")
            print("SecondEye: saved \(pixels.0) x \(pixels.1)")
        } catch {
            print("SecondEye: saving failed: \(error)")
            notify("The photo could not be saved. Try again.")
        }
    }

    /// Not on the main actor: Photos runs the change block on its own queue.
    nonisolated private static func addToLibrary(_ data: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    private static func pixels(_ photo: Data) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (0, 0) }
        return (p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private func notify(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { notice = nil }
        }
    }

    private func show(_ candidates: [ScoredBox], _ subjects: [Subject], motion: CGVector?, aspect: Double, milliseconds new: Double) {
        // Rotating the phone changes the frame shape, so old boxes no longer mean anything.
        if abs(aspect - self.aspect) > 0.01 { stabilizer = Stabilizer() }
        let now = CACurrentMediaTime(), before = Set(boxes.map(\.id))
        boxes = stabilizer.update(candidates, at: now, motion: motion)
        (self.subjects, self.aspect) = (subjects, aspect)
        log.frames += 1
        log.changes += before.symmetricDifference(boxes.map(\.id)).count
        milliseconds = milliseconds == 0 ? new : milliseconds * 0.9 + new * 0.1
        heat = ProcessInfo.processInfo.thermalState
        if now - log.since > 5 {
            if log.since > 0 {
                let seconds = now - log.since
                print(String(format: "SecondEye: %.0f ms, %.1f frames/s, %.1f box changes/s, thermal %d",
                             milliseconds, Double(log.frames) / seconds, Double(log.changes) / seconds, heat.rawValue))
            }
            log = (0, 0, now)
        }
    }
}
