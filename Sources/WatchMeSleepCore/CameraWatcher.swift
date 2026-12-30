import AVFoundation
import CoreImage
import Foundation
import Vision
import os

/// The camera, shared by its two users: the night watch's short looks
/// (`checkPresence`) and the live preview in Settings. The session runs while
/// either needs it and stops when neither does. Frames are analyzed in memory
/// with Vision; nothing is recorded or sent anywhere.
///
/// Unchecked `Sendable`: each property states the one queue it is touched on
/// (main, the session queue or the video queue), and every crossing hops.
public final class CameraWatcher: NSObject, ObservableObject, @unchecked Sendable {
    public static let shared = CameraWatcher()

    /// System Settings > Privacy & Security > Camera.
    static let cameraPrivacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
    )

    @Published public private(set) var isSessionRunning = false
    @Published public private(set) var isFaceDetected = false
    /// The last start found no camera it could use (a Mac without one).
    @Published public private(set) var isCameraMissing = false
    /// Width over height of the frames the camera delivers, once one arrived.
    @Published public private(set) var videoAspectRatio: CGFloat?

    enum User: Hashable {
        case preview
        case look
    }

    /// Who needs the camera. Touched only on main.
    private var users: Set<User> = []

    private let session = AVCaptureSession()
    let sessionQueue = DispatchQueue(label: "CameraWatcher.Session")

    private let videoOutput = AVCaptureVideoDataOutput()
    let videoOutputQueue = DispatchQueue(label: "CameraWatcher.VideoOutput", qos: .userInitiated)
    private let sequenceHandler = VNSequenceRequestHandler()
    /// Core Image's face detector, for its blink classifier (`EyeReading`).
    private let blinkDetector = EyeReading.makeBlinkDetector()

    /// Shadow of `isFaceDetected` on the video queue, so main hears only flips.
    private var faceDetectedShadow = false
    /// Shadow of `videoAspectRatio` on the video queue, for the same reason.
    private var aspectRatioShadow: CGFloat?

    // The running look and its answer: video queue only.
    var presenceLook: PresenceLook?
    // Main only: invalidates queued answers and timeouts after cancellation.
    var presenceGeneration = 0

    // Hardware seams let lifecycle tests use real ownership and queue ordering.
    let cameraAuthorized: () -> Bool
    private let setSessionRunning: @MainActor (CameraWatcher, Bool) -> Void

    init(
        cameraAuthorized: @escaping () -> Bool = { CameraWatcher.isAuthorized },
        setSessionRunning: @escaping @MainActor (CameraWatcher, Bool) -> Void = { watcher, running in
            if running { watcher.startSession() } else { watcher.stopSession() }
        }
    ) {
        self.cameraAuthorized = cameraAuthorized
        self.setSessionRunning = setSessionRunning
        super.init()
    }

    static var isAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    /// A preview layer bound to the capture session, for the Settings preview.
    public func makePreviewLayer() -> AVCaptureVideoPreviewLayer {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        // The whole frame: the preview takes the video's own proportions.
        layer.videoGravity = .resizeAspect
        return layer
    }

    /// The Settings preview appears or goes away.
    @MainActor public func setPreviewActive(_ active: Bool) {
        if active {
            acquire(.preview)
        } else {
            release(.preview)
        }
    }

    // MARK: - Session ownership

    /// Never prompts: without access there is no session to start.
    @MainActor func acquire(_ user: User) {
        guard cameraAuthorized() else { return }
        let wasIdle = users.isEmpty
        users.insert(user)
        if wasIdle { setSessionRunning(self, true) }
    }

    @MainActor func release(_ user: User) {
        guard users.remove(user) != nil, users.isEmpty else { return }
        setSessionRunning(self, false)
    }

    @MainActor private func startSession() {
        Logger.app("camera").info("Camera on for \(String(describing: self.users), privacy: .public)")
        sessionQueue.async {
            let missing = !self.configureSessionIfNeeded()
            DispatchQueue.main.async { self.isCameraMissing = missing }
            guard !missing, !self.session.isRunning else { return }
            self.session.startRunning()
            DispatchQueue.main.async { self.isSessionRunning = true }
        }
    }

    func stopSession() {
        Logger.app("camera").info("Camera off")
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async { self.isSessionRunning = false }
            // Behind the last frames: one processed while the session stopped
            // would otherwise leave the shadow set and the next flip unreported.
            self.videoOutputQueue.async { self.setFaceDetected(false) }
        }
    }

    /// False when there is no camera to use. A camera that was unplugged comes
    /// back as a new device, so a session holding a disconnected one starts over.
    private func configureSessionIfNeeded() -> Bool {
        if let current = session.inputs.first as? AVCaptureDeviceInput, current.device.isConnected,
            !session.outputs.isEmpty {
            return true
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.sessionPreset = .low

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input) else {
            return false
        }

        // 10 fps is enough for eyes and spares Vision work; the camera may not
        // hold it, which is why `PresenceCheck` measures time, not frames.
        if (try? device.lockForConfiguration()) != nil {
            let tenFPS = CMTime(value: 1, timescale: 10)
            if device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameDuration <= tenFPS && tenFPS <= $0.maxFrameDuration
            }) {
                device.activeVideoMinFrameDuration = tenFPS
                device.activeVideoMaxFrameDuration = tenFPS
            }
            device.unlockForConfiguration()
        }

        session.addInput(input)
        guard session.outputs.isEmpty else { return true }

        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ]
        guard session.canAddOutput(videoOutput) else { return false }
        session.addOutput(videoOutput)
        return true
    }

    // MARK: - Frames (video queue)

    private func process(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        publishAspectRatio(of: pixelBuffer)

        let request = EyeReading.makeLandmarksRequest()
        guard (try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .up)) != nil else {
            return
        }

        // Two detectors, because one misreads: Vision's eye aspect ratio took
        // narrow open eyes for closed, and Core Image's blink classifier
        // disagrees with it on exactly those (`EyeReading`).
        let eyes = EyeReading.read(faces: request.results, image: CIImage(cvPixelBuffer: pixelBuffer),
                                   detector: blinkDetector, deciding: presenceLook != nil)

        setFaceDetected(eyes != nil)
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        // Brightness matters only to a running look.
        recordPresence(eyes: eyes, at: time, luma: presenceLook == nil ? nil : Self.meanLuma(pixelBuffer))
    }

    /// Mean luma on 0...1, sampling the luma plane of a full-range 4:2:0
    /// frame on a coarse grid; nil when the frame cannot be read.
    static func meanLuma(_ pixelBuffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for row in stride(from: 0, to: height, by: 8) {
            for column in stride(from: 0, to: width, by: 8) {
                sum += Int(luma[row * rowBytes + column])
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return Double(sum) / Double(count) / 255
    }

    private func publishAspectRatio(of pixelBuffer: CVPixelBuffer) {
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard height > 0 else { return }
        let ratio = CGFloat(CVPixelBufferGetWidth(pixelBuffer)) / CGFloat(height)
        guard aspectRatioShadow != ratio else { return }
        aspectRatioShadow = ratio
        DispatchQueue.main.async { self.videoAspectRatio = ratio }
    }

    func setFaceDetected(_ detected: Bool) {
        guard faceDetectedShadow != detected else { return }
        faceDetectedShadow = detected
        DispatchQueue.main.async { self.isFaceDetected = detected }
    }
}

extension CameraWatcher: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        process(sampleBuffer: sampleBuffer)
    }
}
