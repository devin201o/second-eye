import AVFoundation
import CoreImage

/// Runs the 1x wide camera and hands out upright, downscaled frames, one at a time.
/// All mutable state is only touched on `queue`.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var captures: [Int64: PhotoCapture] = [:]
    /// Knows how the phone is held. Set by the preview.
    @MainActor var rotation: AVCaptureDevice.RotationCoordinator?
    private let queue = DispatchQueue(label: "camera")
    private let context = CIContext()
    private let onFrame: @Sendable (CGImage) async -> Void
    private var configured = false
    private var busy = false
    private var lastFrame = 0.0

    /// At most 5 frames per second, to keep the phone cool. Slower analysis lowers this by itself,
    /// because frames are skipped while one is being analyzed.
    private let minInterval = 0.2
    private let maxSide = 1024.0

    init(onFrame: @escaping @Sendable (CGImage) async -> Void) {
        self.onFrame = onFrame
    }

    enum Failure: Error { case noCamera, captureFailed }

    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if !self.configured { try self.configure() }
                    if !self.session.isRunning { self.session.startRunning() }
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    /// Same angle as the preview, so a frame looks exactly like what is on screen.
    func setRotation(_ angle: CGFloat) {
        queue.async {
            guard let connection = self.output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }

    /// Takes a full-resolution photo, turned by `angle` like the preview or the phone.
    func takePhoto(angle: CGFloat) async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            queue.async {
                guard self.session.isRunning, let connection = self.photoOutput.connection(with: .video), connection.isActive else {
                    return done.resume(throwing: Failure.captureFailed)
                }
                if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                let settings = self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc]) : AVCapturePhotoSettings()
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
                let id = settings.uniqueID
                let capture = PhotoCapture { result in
                    done.resume(with: result)
                    self.queue.async { self.captures[id] = nil }
                }
                self.captures[id] = capture  // the photo output does not keep its delegate alive
                self.photoOutput.capturePhoto(with: settings, delegate: capture)
            }
        }
    }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw Failure.noCamera
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        session.sessionPreset = .photo  // full 4:3 sensor view
        guard session.canAddInput(input) else { session.commitConfiguration(); throw Failure.noCamera }
        session.addInput(input)
        guard session.canAddOutput(output), session.canAddOutput(photoOutput) else {
            session.removeInput(input)
            session.commitConfiguration()
            throw Failure.noCamera
        }
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.addOutput(photoOutput)
        session.commitConfiguration()
        // 48MP is opt-in, the default is about 12MP. The format is only final after the commit.
        if let largest = device.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) {
            photoOutput.maxPhotoDimensions = largest
            print("SecondEye: photos up to \(largest.width) x \(largest.height)")
        }
        configured = true
    }

    func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard !busy, now - lastFrame >= minInterval, let buffer = sample.imageBuffer else { return }
        var frame = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, maxSide / max(frame.extent.width, frame.extent.height))
        frame = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = context.createCGImage(frame, from: frame.extent.integral) else { return }
        (busy, lastFrame) = (true, now)
        Task {
            await onFrame(image)
            queue.async { self.busy = false }
        }
    }
}

/// Receives one photo and reports it exactly once.
private final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private var finish: ((Result<Data, Error>) -> Void)?

    init(finish: @escaping (Result<Data, Error>) -> Void) { self.finish = finish }

    private func report(_ result: Result<Data, Error>) {
        finish?(result)
        finish = nil
    }

    func photoOutput(_: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { report(.failure(error)) } else if let data = photo.fileDataRepresentation() { report(.success(data)) }
    }

    /// Always called last, also when no photo arrived.
    func photoOutput(_: AVCapturePhotoOutput, didFinishCaptureFor _: AVCaptureResolvedPhotoSettings, error: Error?) {
        report(.failure(error ?? Camera.Failure.captureFailed))
    }
}
