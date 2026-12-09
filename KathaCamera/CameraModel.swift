@preconcurrency import AVFoundation
import Combine
import CoreMedia
import Darwin
import HaishinKit
import SRTHaishinKit
import SwiftUI
import VideoToolbox

struct StreamConfiguration: Sendable {
    let address: URL
    let mode: VideoMode
    let bitrate: Int
    let microphone: Bool

    static func callerURL(ip: String, port: String, latency: Int) -> URL? {
        let host = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        var ipv4 = in_addr()
        guard inet_pton(AF_INET, host, &ipv4) == 1,
              host != "0.0.0.0", host != "255.255.255.255",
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
        case connecting = "Connecting"
        case live = "Live"
    }

    let camera = CameraCapture()
    @Published private(set) var status: Status = .disconnected
    @Published private(set) var isStreaming = false
    @Published private(set) var isStopping = false
    @Published private(set) var isConfiguring = false
    @Published private(set) var previewReady = false
    @Published private(set) var lens: CameraLens = .wide
    @Published private(set) var sendRate: Double?
    @Published private(set) var zoom = 1.0
    @Published private(set) var maxZoom = 1.0
    @Published var problem: String?
    @Published private(set) var dimmed = false

    private var operation: Task<Void, Never>?
    private var isBackgrounded = false
    private var savedBrightness: CGFloat?
    private weak var dimmedScreen: UIScreen?
    private var activeMode: VideoMode = .hd30

    func activate() async {
        isBackgrounded = false
        guard operation == nil, !isConfiguring else { return }
        await loadPreview(lens)
    }

    func enterBackground() {
        isBackgrounded = true
        stop()
        previewReady = false
        camera.pause()
    }

    func selectLens(_ choice: CameraLens) async {
        guard choice != lens, !isConfiguring, !isStopping else { return }
        if isStreaming || previewReady {
            isConfiguring = true
            defer { isConfiguring = false }
            do {
                maxZoom = try await camera.configure(lens: choice, mode: activeMode)
                lens = choice
                zoom = 1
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
        zoom = factor
        camera.zoom(to: factor)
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

    func start(_ configuration: StreamConfiguration) {
        guard operation == nil, !isConfiguring, !isBackgrounded else { return }
        problem = nil
        isStreaming = true
        status = .connecting
        let originalIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        operation = Task {
            do {
                guard await Self.requestAccess(.video) else { throw CameraError.cameraPermission }
                if configuration.microphone {
                    guard await Self.requestAccess(.audio) else { throw CameraError.microphonePermission }
                }
                try Task.checkCancellation()
                maxZoom = try await camera.configure(lens: lens, mode: configuration.mode)
                activeMode = configuration.mode
                zoom = min(zoom, maxZoom)
                camera.zoom(to: zoom)
                previewReady = !isBackgrounded
                try Task.checkCancellation()
                try await camera.setMicrophone(configuration.microphone)
                try await send(configuration)
            } catch is CancellationError {
                // The same cleanup runs after an operator stop and after leaving the app.
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            try? await camera.setMicrophone(false)
            setDimmed(false)
            UIApplication.shared.isIdleTimerDisabled = originalIdleSetting
            sendRate = nil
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
    }

    func stop() {
        setDimmed(false)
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
            maxZoom = try await camera.configure(lens: choice, mode: .hd30)
            if isBackgrounded {
                camera.pause()
                return
            }
            if lens != choice { zoom = 1 }
            lens = choice
            activeMode = .hd30
            zoom = min(zoom, maxZoom)
            camera.zoom(to: zoom)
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

    private func send(_ configuration: StreamConfiguration) async throws {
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
            let connection = SRTConnection()
            let stream = SRTStream(connection: connection)
            try await stream.setVideoSettings(encoding)
            await stream.setVideoInputBufferCounts(3)
            await stream.setExpectedMedias(configuration.microphone ? [.video, .audio] : [.video])
            status = .connecting
            do {
                try await connection.connect(configuration.address)
                try Task.checkCancellation()
                if await connection.connected {
                    await stream.publish()
                    let sentMedia = await publish(stream, over: connection, microphone: configuration.microphone)
                    if sentMedia { retryDelay = 1 }
                }
            } catch {
                // Connection failures are retried with a fresh SRT socket and encoder.
            }
            await stream.close()
            await connection.close()
            try Task.checkCancellation()
            status = .disconnected
            sendRate = nil
            problem = "Waiting for OBS. Reconnecting in \(retryDelay) s."
            try await Task.sleep(for: .seconds(retryDelay))
            retryDelay = min(retryDelay * 2, 8)
        }
    }

    private func publish(_ stream: SRTStream, over connection: SRTConnection,
                         microphone: Bool) async -> Bool {
        let video = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(3))
        let audio = AsyncStream<CMSampleBuffer>.makeStream(bufferingPolicy: .bufferingNewest(8))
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

        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
            guard await connection.connected else { break }
            if let stats = await connection.performanceData, stats.byteSentTotal > lastBytes {
                lastBytes = stats.byteSentTotal
                lastChange = .now
                sendRate = stats.mbpsSendRate
                if !sawMedia {
                    status = .live
                    problem = nil
                    sawMedia = true
                }
            } else if lastChange.duration(to: .now) > .seconds(8) {
                break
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
