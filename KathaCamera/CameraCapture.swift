@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

enum CameraLens: String, CaseIterable, Identifiable, Sendable {
    case ultraWide = "Ultra-wide"
    case wide = "Main"
    case telephoto = "Telephoto"

    var id: Self { self }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: return .builtInUltraWideCamera
        case .wide: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        }
    }
}

enum VideoMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case hd30 = "1080p30"
    case hd60 = "1080p60"
    case uhd30 = "4K30"
    case uhd60 = "4K60"

    var id: Self { self }
    var width: Int { self == .hd30 || self == .hd60 ? 1920 : 3840 }
    var height: Int { self == .hd30 || self == .hd60 ? 1080 : 2160 }
    var fps: Int32 { self == .hd30 || self == .uhd30 ? 30 : 60 }
}

struct CaptureReadout: Sendable {
    let minZoom: Double
    let maxZoom: Double
    let fieldOfView: Double
    let preferred: AVCaptureVideoStabilizationMode
    let active: AVCaptureVideoStabilizationMode
}

enum CameraError: LocalizedError {
    case cameraPermission
    case microphonePermission
    case unsupportedFormat(CameraLens, VideoMode)
    case missingCamera(CameraLens)
    case unavailableCapture
    case unavailableMicrophone

    var errorDescription: String? {
        switch self {
        case .cameraPermission:
            return "Allow Camera access in iPhone Settings."
        case .microphonePermission:
            return "Allow Microphone access in iPhone Settings or turn the microphone off."
        case let .unsupportedFormat(lens, mode):
            return "\(lens.rawValue) cannot capture \(mode.rawValue) on this device."
        case let .missingCamera(lens):
            return "The \(lens.rawValue.lowercased()) camera is unavailable."
        case .unavailableCapture:
            return "The camera session could not start."
        case .unavailableMicrophone:
            return "The iPhone microphone could not be attached."
        }
    }
}

// The capture queue owns inputs, sensor configuration and sample delivery.
// The preview layer shares the session through AVFoundation's preview API.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "in.kathacamera.capture", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var currentLens: CameraLens?
    private var currentMode: VideoMode?
    private var focusRevision = 0
    private var wantsRunning = false
    private var stabilization = Stabilization.off
    private var orientation = LandscapeSide.right
    private var requestedZoom: (factor: Double, rate: Float)?
    private var zoomPending = false
    private var videoSink: AsyncStream<CMSampleBuffer>.Continuation?
    private var audioSink: AsyncStream<CMSampleBuffer>.Continuation?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureInterruptionEnded(_:)),
            name: AVCaptureSession.interruptionEndedNotification, object: session
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: session
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func configure(lens: CameraLens, mode: VideoMode) async throws -> CaptureReadout {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let device = try self.configureVideo(lens: lens, mode: mode)
                    self.wantsRunning = true
                    if !self.session.isRunning { self.session.startRunning() }
                    guard self.session.isRunning else { throw CameraError.unavailableCapture }
                    self.applyFraming()
                    continuation.resume(returning: self.readout(device))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureVideo(lens: CameraLens, mode: VideoMode) throws -> AVCaptureDevice {
        if currentLens == lens, currentMode == mode, let videoInput {
            return videoInput.device
        }
        guard let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: .back) else {
            throw CameraError.missingCamera(lens)
        }
        let rate = Double(mode.fps)
        let matchingFormats = device.formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let pixel = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            return dimensions.width == Int32(mode.width) && dimensions.height == Int32(mode.height)
                && (pixel == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    || pixel == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
                && format.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= rate && $0.maxFrameRate >= rate
                }
        }
        guard let format = matchingFormats.first(where: { !$0.isVideoBinned }) ?? matchingFormats.first else {
            throw CameraError.unsupportedFormat(lens, mode)
        }
        let previous = videoInput
        let replacing = currentLens != lens || previous == nil
        let input: AVCaptureDeviceInput
        if !replacing, let previous {
            input = previous
        } else {
            input = try AVCaptureDeviceInput(device: device)
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if replacing {
            if let previous { session.removeInput(previous) }
            guard session.canAddInput(input) else {
                if let previous, session.canAddInput(previous) { session.addInput(previous) }
                throw CameraError.unavailableCapture
            }
            session.addInput(input)
        }

        let addingOutput = !session.outputs.contains(videoOutput)
        do {
            if addingOutput {
                guard session.canAddOutput(videoOutput) else { throw CameraError.unavailableCapture }
                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ]
                videoOutput.setSampleBufferDelegate(self, queue: queue)
                session.addOutput(videoOutput)
            }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
            device.activeFormat = format
            if format.supportedColorSpaces.contains(.sRGB) { device.activeColorSpace = .sRGB }
            device.automaticallyAdjustsVideoHDREnabled = false
            if format.isVideoHDRSupported { device.isVideoHDREnabled = false }
            let interval = CMTime(value: 1, timescale: mode.fps)
            device.activeVideoMinFrameDuration = interval
            device.activeVideoMaxFrameDuration = interval
            if replacing {
                self.requestedZoom = nil
                device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                             min(1, device.maxAvailableVideoZoomFactor))
            }
        } catch {
            if addingOutput, session.outputs.contains(videoOutput) { session.removeOutput(videoOutput) }
            if replacing {
                session.removeInput(input)
                if let previous, session.canAddInput(previous) { session.addInput(previous) }
            }
            throw error
        }
        videoInput = input
        currentLens = lens
        currentMode = mode
        focusRevision += 1
        return device
    }

    func setFraming(_ orientation: LandscapeSide, stabilization: Stabilization) async -> CaptureReadout? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.orientation = orientation
                self.stabilization = stabilization
                self.applyFraming()
                continuation.resume(returning: self.videoInput.map { self.readout($0.device) })
            }
        }
    }

    func framingReadout() async -> CaptureReadout? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.videoInput.map { self.readout($0.device) })
            }
        }
    }

    private func applyFraming() {
        guard let device = videoInput?.device, let connection = videoOutput.connection(with: .video) else {
            return
        }
        if connection.isVideoOrientationSupported, connection.videoOrientation != orientation.video {
            connection.videoOrientation = orientation.video
        }
        if connection.isVideoStabilizationSupported {
            let mode = stabilization.mode(for: device.activeFormat)
            if connection.preferredVideoStabilizationMode != mode {
                connection.preferredVideoStabilizationMode = mode
            }
        }
    }

    private func readout(_ device: AVCaptureDevice) -> CaptureReadout {
        let connection = videoOutput.connection(with: .video)
        let supported = connection?.isVideoStabilizationSupported == true
        return CaptureReadout(
            minZoom: Double(device.minAvailableVideoZoomFactor),
            maxZoom: Double(device.maxAvailableVideoZoomFactor),
            fieldOfView: Double(device.activeFormat.videoFieldOfView),
            preferred: supported ? connection?.preferredVideoStabilizationMode ?? .off : .off,
            active: supported ? connection?.activeVideoStabilizationMode ?? .off : .off
        )
    }

    func setMicrophone(_ enabled: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configureMicrophone(enabled)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureMicrophone(_ enabled: Bool) throws {
        guard enabled != (audioInput != nil) else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if enabled {
            guard let device = AVCaptureDevice.default(for: .audio) else {
                throw CameraError.unavailableMicrophone
            }
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw CameraError.unavailableMicrophone }
            session.addInput(input)
            guard session.canAddOutput(audioOutput) else {
                session.removeInput(input)
                throw CameraError.unavailableMicrophone
            }
            audioOutput.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(audioOutput)
            audioInput = input
        } else if let audioInput {
            session.removeOutput(audioOutput)
            session.removeInput(audioInput)
            self.audioInput = nil
        }
    }

    func setSinks(video: AsyncStream<CMSampleBuffer>.Continuation?,
                  audio: AsyncStream<CMSampleBuffer>.Continuation?) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.videoSink?.finish()
                self.audioSink?.finish()
                self.videoSink = video
                self.audioSink = audio
                continuation.resume()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === videoOutput {
            videoSink?.yield(sampleBuffer)
        } else {
            audioSink?.yield(sampleBuffer)
        }
    }

    func pause() {
        queue.async {
            self.wantsRunning = false
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func recoverCapture() {
        queue.async {
            if self.wantsRunning, !self.session.isRunning, !self.session.isInterrupted {
                self.session.startRunning()
            }
        }
    }

    @objc private func captureInterruptionEnded(_ note: Notification) {
        recoverCapture()
    }

    @objc private func captureRuntimeError(_ note: Notification) {
        if (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset {
            recoverCapture()
        }
    }

    func zoom(to requested: Double, rate: Float) {
        queue.async {
            self.requestedZoom = (requested, rate)
            guard !self.zoomPending else { return }
            self.zoomPending = true
            self.queue.asyncAfter(deadline: .now() + .milliseconds(33)) {
                self.zoomPending = false
                guard let target = self.requestedZoom, let device = self.videoInput?.device else { return }
                self.requestedZoom = nil
                let factor = max(device.minAvailableVideoZoomFactor,
                                 min(CGFloat(target.factor), device.maxAvailableVideoZoomFactor))
                self.withLockedDevice(device) {
                    device.ramp(toVideoZoomFactor: factor, withRate: target.rate)
                }
            }
        }
    }

    func focus(at point: CGPoint, lock: Bool) {
        queue.async {
            guard let device = self.videoInput?.device else { return }
            self.focusRevision += 1
            self.withLockedDevice(device) {
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
                let focus: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
                if device.isFocusModeSupported(focus) { device.focusMode = focus }
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
                let exposure: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
                if device.isExposureModeSupported(exposure) { device.exposureMode = exposure }
            }
            if lock { self.lockFocusWhenSettled(revision: self.focusRevision, attempts: 8) }
        }
    }

    private func lockFocusWhenSettled(revision: Int, attempts: Int) {
        queue.asyncAfter(deadline: .now() + .milliseconds(160)) {
            guard self.focusRevision == revision, let device = self.videoInput?.device else { return }
            if attempts > 0, device.isAdjustingFocus || device.isAdjustingExposure {
                self.lockFocusWhenSettled(revision: revision, attempts: attempts - 1)
                return
            }
            self.withLockedDevice(device) {
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            }
        }
    }

    private func withLockedDevice(_ device: AVCaptureDevice, _ action: () -> Void) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        action()
    }
}
