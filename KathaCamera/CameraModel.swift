@preconcurrency import AVFoundation
import Combine
import CoreMedia
import Darwin
import HaishinKit
import SRTHaishinKit
import SwiftUI
import VideoToolbox

struct StreamConfiguration: Sendable {
    let address: URL?
    let mode: VideoMode
    let bitrate: Int
    let microphone: Bool
    let videoQueue: Int

    static func callerURL(ip: String, port: String, latency: Int) -> URL? {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = LocalIPv4.parse(host), value != 0, value != UInt32.max,
              value >> 24 != 127, value >> 28 < 14,
              let number = Int(port), (1...65535).contains(number) else { return nil }
        var components = URLComponents()
        components.scheme = "srt"
        components.host = host
        components.port = number
        // libsrt uses milliseconds here. OBS's FFmpeg URL uses microseconds.
        components.queryItems = [
            .init(name: "mode", value: "caller"),
            .init(name: "latency", value: String(latency))
        ]
        return components.url
    }
}

@MainActor
final class CameraModel: ObservableObject {
    enum Status: String {
        case disconnected = "Disconnected"
        case searching = "Searching"
        case connecting = "Connecting"
        case live = "Live"
        case waiting = "Waiting for OBS"
        case waitingUSB = "Waiting for USB"
    }

    let camera = CameraCapture()
    private let usb = USBVideoServer()
    @Published var settings = CameraSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.connection != oldValue.connection { updateUSBListener() }
            if settings.stabilization != oldValue.stabilization { updateFraming() }
            if settings.rotation != oldValue.rotation { requestRotation() }
        }
    }
    @Published private(set) var status: Status = .disconnected
    @Published private(set) var isStreaming = false
    @Published private(set) var isStopping = false
    @Published private(set) var isConfiguring = false
    @Published private(set) var previewReady = false
    @Published private(set) var lens: CameraLens = .wide
    @Published private(set) var sendRate: Double?
    @Published private(set) var rtt: Double?
    @Published private(set) var streamTarget: Int?
    @Published private(set) var streamMode: VideoMode?
    @Published private(set) var interfaces: [LocalIPv4] = []
    @Published private(set) var isTesting = false
    @Published private(set) var testResult: String?
    @Published private(set) var zoom = 1.0
    @Published private(set) var minZoom = 1.0
    @Published private(set) var maxZoom = 1.0
    @Published private(set) var previewStabilization = AVCaptureVideoStabilizationMode.off
    @Published private(set) var activeStabilization = "Off"
    @Published private(set) var previewStabReport = "Off"
    @Published private(set) var captureSide = LandscapeSide.right
    @Published private(set) var focusLocked = false
    @Published var problem: String?
    @Published private(set) var dimmed = false

    private var operation: Task<Void, Never>?
    private var isBackgrounded = false
    private var savedBrightness: CGFloat?
    private weak var dimmedScreen: UIScreen?
    private var activeMode: VideoMode = .hd30
    private var fieldOfView = 0.0
    private var lastFocus = CGPoint(x: 0.5, y: 0.5)
    private var focusMaps: [LandscapeSide: PreviewFocusMap] = [:]
    private var framingRevision = 0
    private var testTask: Task<Void, Never>?
    private var zoomHold: Task<Void, Never>?
    private var rotationTask: Task<Void, Never>?
    private var canSwitchLens = false

    var focalLabel: String {
        guard fieldOfView > 0, fieldOfView < 180 else { return "" }
        let equivalent = 18 / tan(fieldOfView * .pi / 360) * zoom
        return "≈\(Int(equivalent.rounded())) mm"
    }

    var route: LocalIPv4? {
        let address = settings.connection == .cable ? settings.wifi.address : settings.profile.address
        if let peer = LocalIPv4.parse(address.trimmingCharacters(in: .whitespacesAndNewlines)),
           let match = interfaces.filter({ $0.address != peer && $0.contains(peer) })
            .max(by: { $0.mask.nonzeroBitCount < $1.mask.nonzeroBitCount }) { return match }
        return nil
    }

    var isLinkBusy: Bool { isStreaming || isTesting }

    func refreshNetwork() { interfaces = LocalIPv4.current() }

    func activate() async {
        isBackgrounded = false
        updateUSBListener()
        refreshNetwork()
        requestRotation()
        guard operation == nil, !isConfiguring else { return }
        await loadPreview(lens)
    }

    func enterBackground() {
        isBackgrounded = true
        testTask?.cancel()
        rotationTask?.cancel()
        usb.stop()
        endZoomHold()
        stop()
        previewReady = false
        camera.pause()
    }

    func selectLens(_ choice: CameraLens) async {
        guard choice != lens, !isConfiguring, !isStopping,
              !isStreaming || canSwitchLens else { return }
        if isStreaming || previewReady {
            isConfiguring = true
            defer { isConfiguring = false }
            do {
                let readout = try await camera.configure(lens: choice, mode: activeMode)
                lens = choice
                readCapture(readout)
                setZoom(1)
                focusLocked = false
                lastFocus = CGPoint(x: 0.5, y: 0.5)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            if isBackgrounded { camera.pause() }
        } else {
            await loadPreview(choice)
        }
    }

    func setZoom(_ factor: Double) {
        guard factor.isFinite else { return }
        zoom = max(minZoom, min(factor, maxZoom))
        camera.zoom(to: zoom, rate: settings.zoomSpeed.ramp)
    }

    func beginZoomHold(_ direction: Double) {
        endZoomHold()
        zoomHold = Task {
            while !Task.isCancelled {
                let target = zoom * pow(2, direction * Double(settings.zoomSpeed.ramp) * 0.055)
                setZoom(target)
                if zoom == minZoom || zoom == maxZoom { break }
                do { try await Task.sleep(for: .milliseconds(75)) } catch { break }
            }
        }
    }

    func endZoomHold() {
        zoomHold?.cancel()
        zoomHold = nil
    }

    func focus(at sensorPoint: CGPoint, lock: Bool) {
        lastFocus = sensorPoint
        focusLocked = lock
        camera.focus(at: sensorPoint, lock: lock)
    }

    func storeFocusMap(_ map: PreviewFocusMap, for side: LandscapeSide) { focusMaps[side] = map }

    func focusFromRemote(x: Double, y: Double) -> Bool {
        if let map = focusMaps[captureSide] {
            focus(at: map.convert(x: x, y: y), lock: false)
            return true
        }
        if let other = focusMaps[captureSide.opposite] {
            focus(at: other.convert(x: 1 - x, y: 1 - y), lock: false)
            return true
        }
        return false
    }

    func setFocusLock(_ locked: Bool) { focus(at: lastFocus, lock: locked) }

    func sceneOrientationChanged(_ interface: UIInterfaceOrientation) {
        guard interface.isLandscape else { return }
        let side: LandscapeSide = interface == .landscapeLeft ? .left : .right
        guard side != captureSide else { return }
        captureSide = side
        updateFraming()
    }

    func reportPreviewStabilization(_ text: String) {
        if previewStabReport != text { previewStabReport = text }
    }

    private func requestRotation() {
        rotationTask?.cancel()
        let side = settings.rotation
        let scene = KathaOrientation.request(side) { [weak self] in
            self?.problem = "iOS could not rotate the window. Check the system orientation lock."
        }
        guard let scene else { return }
        rotationTask = Task { [weak self, weak scene] in
            // A 180° rotation can leave the view's bounds unchanged.
            for _ in 0..<25 {
                guard let self, let scene, !Task.isCancelled else { return }
                let actual = scene.interfaceOrientation
                self.sceneOrientationChanged(actual)
                if actual.isLandscape, self.captureSide == side { return }
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
        }
    }

    private func updateFraming() {
        framingRevision += 1
        let revision = framingRevision
        let side = captureSide
        let stabilization = settings.stabilization
        Task {
            guard revision == framingRevision else { return }
            if let report = await camera.setFraming(side, stabilization: stabilization),
               revision == framingRevision {
                readCapture(report)
                try? await Task.sleep(for: .milliseconds(350))
                if let active = await camera.framingReadout(), revision == framingRevision {
                    readCapture(active)
                }
            }
        }
    }

    private func readCapture(_ report: CaptureReadout) {
        if minZoom != report.minZoom { minZoom = report.minZoom }
        if maxZoom != report.maxZoom { maxZoom = report.maxZoom }
        fieldOfView = report.fieldOfView
        if previewStabilization != report.preferred { previewStabilization = report.preferred }
        let active = Stabilization.label(report.active)
        if activeStabilization != active { activeStabilization = active }
    }

    func setDimmed(_ enabled: Bool) {
        guard dimmed != enabled else { return }
        if enabled {
            let screen = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })?.screen
            dimmedScreen = screen
            savedBrightness = screen?.brightness
            screen?.brightness = 0
        } else {
            if let savedBrightness { dimmedScreen?.brightness = savedBrightness }
            savedBrightness = nil
            dimmedScreen = nil
        }
        dimmed = enabled
    }

    private func updateUSBListener() {
        if !isBackgrounded && settings.connection == .cable { usb.start() }
        else { usb.stop() }
    }

    private func configuration() -> StreamConfiguration? {
        if settings.connection == .cable {
            guard settings.usbPortNumber != nil else { return nil }
            return StreamConfiguration(address: nil, mode: settings.mode, bitrate: settings.bitrate,
                                       microphone: settings.microphone, videoQueue: 1)
        }
        let target = settings.profile.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = StreamConfiguration.callerURL(ip: target, port: settings.port,
                                                     latency: settings.latency),
              !interfaces.contains(where: { $0.ip == target }) else { return nil }
        return StreamConfiguration(address: url, mode: settings.mode, bitrate: settings.bitrate,
                                   microphone: settings.microphone, videoQueue: settings.videoQueue)
    }

    func testConnection() {
        guard !isLinkBusy, !isBackgrounded else { return }
        refreshNetwork()
        guard let configuration = configuration() else {
            testResult = settings.connection == .cable ? "Enter a valid OBS UDP port."
                : "Enter the laptop’s IPv4 address and a valid port. Use the laptop address shown by ipconfig."
            return
        }
        let matchesSubnet = route != nil
        let profile = settings.connection
        isTesting = true
        status = .searching
        testResult = configuration.address == nil ? "Checking for the USB companion…" : "Checking the selected laptop address…"
        testTask = Task {
            await Task.yield()
            status = .connecting
            if let address = configuration.address {
                let result = await Self.probe(address)
                if !Task.isCancelled, result, let host = address.host {
                    remember(host, for: profile)
                    testResult = "OBS answered over SRT. No video was sent. If needed, reopen the OBS Media Source before starting."
                } else if !Task.isCancelled {
                    testResult = !matchesSubnet
                        ? "No SRT response. The address is outside the local subnets shown below. Check ipconfig or switch connection profiles."
                        : "No SRT response. Open the OBS source, check the port and UDP firewall rule, and allow Local Network access. Avoid isolated guest Wi-Fi."
                }
            } else {
                usb.start()
                for _ in 0..<20 {
                    if usb.snapshot().hasClient || usb.snapshot().error != nil { break }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                }
                let state = usb.snapshot()
                if !Task.isCancelled {
                    testResult = state.error ?? (state.hasClient
                        ? "The Windows companion reached the phone over USB. Start the camera to test the picture in OBS."
                        : "The phone is waiting for the Windows companion. Plug in a data cable, unlock and trust the PC, then run KathaCamUSB.exe.")
                }
            }
            isTesting = false
            status = .disconnected
            testTask = nil
        }
    }

    private static func probe(_ url: URL) async -> Bool {
        let connection = SRTConnection()
        do { try await connection.connect(url) } catch { return false }
        let connected = await connection.connected
        await connection.close()
        return connected
    }

    private func remember(_ address: String, for profile: ConnectionKind) {
        var updated = settings
        switch profile {
        case .wifi: updated.wifi.remember(address)
        case .tethering: updated.tethering.remember(address)
        case .cable: return
        }
        settings = updated
    }

    @discardableResult
    func start() -> Bool {
        guard operation == nil, !isTesting, !isConfiguring, !isBackgrounded else { return false }
        refreshNetwork()
        guard let configuration = configuration() else {
            problem = settings.connection == .cable ? "Enter a valid OBS UDP port."
                : "Enter the laptop’s IPv4 address and a port between 1 and 65535."
            return false
        }
        let profile = settings.connection
        problem = nil
        isStreaming = true
        status = .searching
        streamTarget = configuration.bitrate
        streamMode = configuration.mode
        let originalIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        operation = Task {
            do {
                guard await Self.requestAccess(.video) else { throw CameraError.cameraPermission }
                if configuration.microphone {
                    guard await Self.requestAccess(.audio) else { throw CameraError.microphonePermission }
                }
                try Task.checkCancellation()
                readCapture(try await camera.configure(lens: lens, mode: configuration.mode))
                activeMode = configuration.mode
                setZoom(zoom)
                previewReady = !isBackgrounded
                try Task.checkCancellation()
                try await camera.setMicrophone(configuration.microphone)
                canSwitchLens = true
                try await send(configuration, profile: profile)
            } catch is CancellationError {
                // The same cleanup runs after an operator stop and after leaving the app.
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            try? await camera.setMicrophone(false)
            canSwitchLens = false
            setDimmed(false)
            UIApplication.shared.isIdleTimerDisabled = originalIdleSetting
            sendRate = nil
            rtt = nil
            streamTarget = nil
            streamMode = nil
            status = .disconnected
            if isBackgrounded {
                camera.pause()
            } else {
                await loadPreview(lens, clearProblem: false)
            }
            isStreaming = false
            isStopping = false
            operation = nil
        }
        return true
    }

    func stop() {
        setDimmed(false)
        endZoomHold()
        guard let operation else { return }
        isStopping = true
        operation.cancel()
    }

    private func loadPreview(_ choice: CameraLens, clearProblem: Bool = true) async {
        guard !isConfiguring else { return }
        isConfiguring = true
        defer { isConfiguring = false }
        do {
            guard await Self.requestAccess(.video) else { throw CameraError.cameraPermission }
            guard !isBackgrounded else { return }
            readCapture(try await camera.configure(lens: choice, mode: .hd30))
            if isBackgrounded {
                camera.pause()
                return
            }
            if lens != choice { zoom = 1 }
            lens = choice
            activeMode = .hd30
            setZoom(zoom)
            previewReady = true
            if clearProblem { problem = nil }
        } catch {
            if clearProblem || problem == nil { problem = error.localizedDescription }
        }
    }

    private static func requestAccess(_ mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: mediaType)
        default: return false
        }
    }

    private func send(_ configuration: StreamConfiguration, profile: ConnectionKind) async throws {
        let encoding = VideoCodecSettings(
            videoSize: CGSize(width: configuration.mode.width, height: configuration.mode.height),
            bitRate: configuration.bitrate * 1_000_000,
            profileLevel: kVTProfileLevel_H264_High_AutoLevel as String,
            maxKeyFrameIntervalDuration: 1,
            allowFrameReordering: false,
            dataRateLimits: nil,
            isLowLatencyRateControlEnabled: true,
            expectedFrameRate: Double(configuration.mode.fps)
        )
        var retryDelay = 1
        while !Task.isCancelled {
            let localRelay: LoopbackTSReceiver?
            if configuration.address == nil {
                usb.start()
                status = .waitingUSB
                problem = "Waiting for the Windows USB companion."
                while !usb.snapshot().hasClient {
                    if let message = usb.snapshot().error {
                        throw USBTransportError.listener(message)
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                localRelay = try LoopbackTSReceiver(server: usb)
            } else {
                localRelay = nil
            }
            guard let destination = configuration.address ?? localRelay?.address else { return }
            let connection = SRTConnection()
            let stream = SRTStream(connection: connection)
            do {
                try await stream.setVideoSettings(encoding)
            } catch {
                await localRelay?.stop()
                throw error
            }
            await stream.setVideoInputBufferCounts(configuration.videoQueue)
            await stream.setExpectedMedias(configuration.microphone ? [.video, .audio] : [.video])
            status = .connecting
            do {
                try await connection.connect(destination)
                try Task.checkCancellation()
                if await connection.connected {
                    if let host = configuration.address?.host { remember(host, for: profile) }
                    await stream.publish()
                    let sentMedia = await publish(stream, over: connection, configuration: configuration)
                    if sentMedia { retryDelay = 1 }
                }
            } catch {
                // Connection failures are retried with a fresh SRT socket and encoder.
            }
            await stream.close()
            await connection.close()
            await localRelay?.stop()
            try Task.checkCancellation()
            status = configuration.address == nil ? .waitingUSB : .waiting
            sendRate = nil
            rtt = nil
            problem = configuration.address == nil ? "Waiting for the Windows USB companion."
                : "Retrying in \(retryDelay) s. Check OBS, the laptop IP, and UDP firewall."
            try await Task.sleep(for: .seconds(retryDelay))
            retryDelay = min(retryDelay * 2, 8)
        }
    }

    private func publish(_ stream: SRTStream, over connection: SRTConnection,
                         configuration: StreamConfiguration) async -> Bool {
        let microphone = configuration.microphone
        let video = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(configuration.videoQueue))
        let audio = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(6))
        let videoPump = Task.detached(priority: .userInitiated) {
            for await sample in video.stream {
                guard !Task.isCancelled else { break }
                await stream.append(sample)
            }
        }
        let audioPump = microphone ? Task.detached(priority: .userInitiated) {
            for await sample in audio.stream {
                guard !Task.isCancelled else { break }
                guard let (buffer, time) = Self.audioPayload(sample) else { continue }
                await stream.append(buffer, when: time)
            }
        } : nil

        await camera.setSinks(video: video.continuation, audio: microphone ? audio.continuation : nil)
        var sawMedia = false
        var lastBytes: UInt64 = 0
        var lastChange = ContinuousClock.now
        var lastUSBBytes = usb.snapshot().bytesSent
        var lastUSBSample = ProcessInfo.processInfo.systemUptime

        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
            guard await connection.connected else { break }
            if configuration.address == nil {
                let sample = usb.snapshot()
                guard sample.hasClient else { break }
                let now = ProcessInfo.processInfo.systemUptime
                if sample.bytesSent > lastUSBBytes {
                    sendRate = Double(sample.bytesSent - lastUSBBytes) * 8 / (now - lastUSBSample) / 1_000_000
                    lastChange = .now
                    if !sawMedia {
                        status = .live
                        problem = nil
                        sawMedia = true
                    }
                } else if lastChange.duration(to: .now) > .seconds(8) {
                    break
                }
                lastUSBSample = now
                lastUSBBytes = sample.bytesSent
            } else if let stats = await connection.performanceData, stats.byteSentTotal > lastBytes {
                lastBytes = stats.byteSentTotal
                lastChange = .now
                sendRate = stats.mbpsSendRate
                rtt = stats.msRTT.isFinite && stats.msRTT > 0 ? stats.msRTT : nil
                if !sawMedia {
                    status = .live
                    problem = nil
                    sawMedia = true
                }
            } else if lastChange.duration(to: .now) > .seconds(8) {
                break
            }
            if settings.stabilization != .off, let report = await camera.framingReadout() {
                readCapture(report)
            }
        }

        videoPump.cancel()
        audioPump?.cancel()
        await camera.setSinks(video: nil, audio: nil)
        audio.continuation.finish()
        await videoPump.value
        await audioPump?.value
        return sawMedia
    }

    nonisolated private static func audioPayload(_ sample: CMSampleBuffer) -> (AVAudioPCMBuffer, AVAudioTime)? {
        let frameCount = CMSampleBufferGetNumSamples(sample)
        guard frameCount > 0, let description = CMSampleBufferGetFormatDescription(sample) else {
            return nil
        }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard format.sampleRate > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(frameCount)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frameCount), into: pcm.mutableAudioBufferList
        ) == noErr else { return nil }
        let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let time = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds),
                               sampleTime: AVAudioFramePosition(seconds * format.sampleRate),
                               atRate: format.sampleRate)
        return (pcm, time)
    }
}

private enum USBTransportError: LocalizedError {
    case listener(String)
    var errorDescription: String? {
        switch self { case .listener(let message): return message }
    }
}
