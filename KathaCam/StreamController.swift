import AVFoundation
import Foundation
import HaishinKit
import SRTHaishinKit
import UIKit
import VideoToolbox

enum Lens: String, CaseIterable, Identifiable {
    case ultraWide = "Ultra Wide"
    case wide = "Wide"
    case telephoto = "Telephoto"

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: return .builtInUltraWideCamera
        case .wide: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        }
    }
}

enum VideoMode: String, CaseIterable, Identifiable {
    case hd30 = "1080p30"
    case hd60 = "1080p60"
    case uhd30 = "4K30"
    case uhd60 = "4K60"

    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .hd30, .hd60: return CGSize(width: 1920, height: 1080)
        case .uhd30, .uhd60: return CGSize(width: 3840, height: 2160)
        }
    }

    var fps: Int {
        switch self {
        case .hd30, .uhd30: return 30
        case .hd60, .uhd60: return 60
        }
    }
}

enum StreamState: Equatable {
    case idle
    case connecting
    case live
    case reconnecting
}

@MainActor
final class StreamController: ObservableObject {
    @Published var state: StreamState = .idle
    @Published var statusText: String = "Not streaming"
    @Published var errorText: String?
    @Published var batteryPercent: Int = -1
    @Published var thermalWarning: Bool = false
    @Published var zoom: Double = 1.0
    @Published var focusLocked: Bool = false
    @Published var currentLens: Lens = .wide

    let previewView: MTHKView = {
        let view = MTHKView(frame: .zero)
        view.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }()

    private let mixer = MediaMixer()
    private let connection = SRTConnection()
    private lazy var stream = SRTStream(connection: connection)

    private var currentDevice: AVCaptureDevice?
    private var didSetup = false
    private var shouldStream = false
    private var streamTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        startMonitoring()
    }

    // MARK: - Setup

    func setup(mode: VideoMode, bitrateMbps: Double, micEnabled: Bool) async {
        guard !didSetup else {
            await applySettings(mode: mode, bitrateMbps: bitrateMbps, micEnabled: micEnabled)
            return
        }
        didSetup = true

        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else {
            errorText = "Camera permission denied. Allow camera access in iPhone Settings > KathaCam."
            statusText = "Camera permission denied"
            return
        }

        do {
            if let device = AVCaptureDevice.default(Lens.wide.deviceType, for: .video, position: .back) {
                currentDevice = device
                configureFormat(device: device, mode: mode)
                try await mixer.attachVideo(device)
            } else {
                errorText = "No back camera found on this iPhone."
            }
        } catch {
            errorText = "Camera start failed: \(error.localizedDescription)"
        }

        await attachAudioIfNeeded(micEnabled: micEnabled)
        await mixer.addOutput(stream)
        await stream.addOutput(previewView)
        await mixer.startRunning()
        await applyVideoSettings(mode: mode, bitrateMbps: bitrateMbps)
        statusText = "Preview ready"
    }

    func applySettings(mode: VideoMode, bitrateMbps: Double, micEnabled: Bool) async {
        if let device = currentDevice {
            configureFormat(device: device, mode: mode)
        }
        await attachAudioIfNeeded(micEnabled: micEnabled)
        await applyVideoSettings(mode: mode, bitrateMbps: bitrateMbps)
    }

    private func attachAudioIfNeeded(micEnabled: Bool) async {
        do {
            if micEnabled {
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard granted else {
                    errorText = "Microphone permission denied. Mic audio stays off."
                    try await mixer.attachAudio(nil)
                    return
                }
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                try await mixer.attachAudio(AVCaptureDevice.default(for: .audio))
            } else {
                // Audio is OFF by default: stream audio comes from the mixer.
                try await mixer.attachAudio(nil)
            }
        } catch {
            errorText = "Audio setup failed: \(error.localizedDescription)"
        }
    }

    private func applyVideoSettings(mode: VideoMode, bitrateMbps: Double) async {
        let settings = VideoCodecSettings(
            videoSize: mode.size,
            bitRate: Int(bitrateMbps * 1_000_000),
            profileLevel: kVTProfileLevel_H264_High_AutoLevel as String,
            maxKeyFrameIntervalDuration: 1,
            scalingMode: .trim,
            bitRateMode: .average,
            allowFrameReordering: false,
            isHardwareEncoderEnabled: true
        )
        await stream.setVideoSettings(settings)
    }

    /// Pick a capture format that matches the chosen resolution and frame rate.
    private func configureFormat(device: AVCaptureDevice, mode: VideoMode) {
        let targetWidth = Int32(mode.size.width)
        let targetHeight = Int32(mode.size.height)
        let fps = Double(mode.fps)

        let matching = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width == targetWidth, dims.height == targetHeight else { return false }
            return format.videoSupportedFrameRateRanges.contains { range in
                range.minFrameRate <= fps && fps <= range.maxFrameRate
            }
        }
        // Prefer a format whose max frame rate is exactly what we need (less heat).
        let chosen = matching.first { format in
            format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate == fps }
        } ?? matching.first

        guard let format = chosen else { return }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(mode.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            errorText = "Could not set \(mode.rawValue) on this lens: \(error.localizedDescription)"
        }
    }

    // MARK: - Lens / zoom / focus

    func switchLens(_ lens: Lens, mode: VideoMode) async {
        guard let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: .back) else {
            errorText = "\(lens.rawValue) lens not available on this iPhone."
            return
        }
        currentLens = lens
        currentDevice = device
        focusLocked = false
        zoom = 1.0
        configureFormat(device: device, mode: mode)
        do {
            try await mixer.attachVideo(device)
        } catch {
            errorText = "Lens switch failed: \(error.localizedDescription)"
        }
    }

    func setZoom(_ value: Double) {
        zoom = value
        guard let device = currentDevice else { return }
        let maxZoom = min(Double(device.activeFormat.videoMaxZoomFactor), 10.0)
        let clamped = max(1.0, min(value, maxZoom))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = CGFloat(clamped)
            device.unlockForConfiguration()
        } catch {
            // Zoom is best-effort; ignore transient lock failures.
        }
    }

    /// point is normalized 0...1 in preview coordinates (landscape).
    func focus(at point: CGPoint, lock: Bool) {
        guard let device = currentDevice else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                device.focusMode = lock ? .locked : .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                device.exposureMode = lock ? .locked : .continuousAutoExposure
            }
            device.unlockForConfiguration()
            focusLocked = lock
        } catch {
            errorText = "Focus failed: \(error.localizedDescription)"
        }
    }

    func unlockFocusExposure() {
        guard let device = currentDevice else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
            focusLocked = false
        } catch {
            errorText = "Focus unlock failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Streaming

    func startStreaming(host: String, port: Int, latencyMs: Int, mode: VideoMode, bitrateMbps: Double, micEnabled: Bool) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            errorText = "Enter the laptop IP address in Settings first."
            return
        }
        errorText = nil
        shouldStream = true
        UIApplication.shared.isIdleTimerDisabled = true
        state = .connecting
        statusText = "Connecting to \(trimmedHost):\(port)…"

        streamTask?.cancel()
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.applySettings(mode: mode, bitrateMbps: bitrateMbps, micEnabled: micEnabled)
            var attempt = 0
            while self.shouldStream && !Task.isCancelled {
                attempt += 1
                do {
                    // SRT socket options are passed as URL query parameters.
                    // libsrt reads "latency" in milliseconds on the sender side.
                    let urlString = "srt://\(trimmedHost):\(port)?latency=\(latencyMs)"
                    guard let url = URL(string: urlString) else {
                        throw URLError(.badURL)
                    }
                    try await self.connection.connect(url)
                    try await self.stream.publish()
                    self.state = .live
                    self.statusText = "LIVE to OBS (\(trimmedHost):\(port))"
                    return
                } catch {
                    if !self.shouldStream || Task.isCancelled { return }
                    self.state = .reconnecting
                    self.statusText = "Connection failed (try \(attempt)). Retrying in 3 seconds…"
                    self.errorText = "Check OBS is listening first, IP is correct, and Windows Firewall allows OBS. (\(error.localizedDescription))"
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
        }
    }

    func stopStreaming() {
        shouldStream = false
        streamTask?.cancel()
        streamTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        state = .idle
        statusText = "Not streaming"
        Task {
            await connection.close()
        }
    }

    var isStreaming: Bool {
        state == .live || state == .connecting || state == .reconnecting
    }

    // MARK: - Battery / thermal monitoring

    private func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let level = UIDevice.current.batteryLevel
                self.batteryPercent = level < 0 ? -1 : Int(level * 100)
                let thermal = ProcessInfo.processInfo.thermalState
                self.thermalWarning = thermal == .serious || thermal == .critical
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}
