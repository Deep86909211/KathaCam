import Combine
import Foundation
import UIKit

@MainActor
final class RemoteControl: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var port: UInt16?
    @Published private(set) var pin = ""
    @Published private(set) var error: String?
    private var server: RemoteHTTP?
    private var generation = UUID()

    func setEnabled(_ enabled: Bool, camera: CameraModel) {
        if !enabled { stop(); return }
        guard server == nil else { return }
        camera.refreshNetwork()
        guard let file = Bundle.main.url(forResource: "Remote", withExtension: "html"),
              let page = try? Data(contentsOf: file) else {
            error = "The remote page could not be loaded."
            return
        }
        let token = UUID()
        generation = token
        pin = String(Int.random(in: 10_000_000...99_999_999))
        error = nil
        self.enabled = true
        let server = RemoteHTTP(pin: pin, page: page) { [weak self, weak camera] action in
            guard let self, self.generation == token, let camera else { return (503, Data()) }
            if let action, let message = await camera.applyRemote(action) {
                return (409, Self.encode(["error": message]))
            }
            return (200, Self.encode(RemoteState(camera)))
        }
        self.server = server
        server.start { [weak self] port, message in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let message {
                    self.stop()
                    self.error = message
                } else {
                    self.port = port
                }
            }
        }
    }

    func stop() {
        generation = UUID()
        server?.stop()
        server = nil
        enabled = false
        port = nil
        pin = ""
    }

    func urls(for camera: CameraModel) -> [String] {
        guard let port else { return [] }
        var addresses = camera.interfaces.filter(\.isLAN).map(\.ip)
        if let ip = camera.route?.ip {
            addresses.removeAll { $0 == ip }
            addresses.insert(ip, at: 0)
        }
        return addresses.map { "http://\($0):\(port)" }
    }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
    }
}

private struct RemoteState: Encodable {
    let status: String
    let running: Bool
    let stopping: Bool
    let statusMessage: String?
    let rate: Double?
    let rtt: Double?
    let liveTarget: Int?
    let liveMode: String?
    let battery: Int?
    let thermal: String
    let lens: String
    let zoom: Double
    let minZoom: Double
    let maxZoom: Double
    let focal: String
    let zoomSpeed: String
    let focusLocked: Bool
    let mode: String
    let bitrate: Int
    let stabilization: String
    let activeStabilization: String
    let grid: Bool
    let cross: Bool
    let safeMargins: Bool
    let level: Bool
    let rotation: String
    let activeRotation: String
    let dimmed: Bool

    @MainActor init(_ camera: CameraModel) {
        let settings = camera.settings
        status = camera.status.rawValue
        running = camera.isStreaming
        stopping = camera.isStopping
        statusMessage = camera.problem
        rate = camera.sendRate.flatMap { $0.isFinite ? $0 : nil }
        rtt = camera.rtt
        liveTarget = camera.streamTarget
        liveMode = camera.streamMode?.rawValue
        let charge = UIDevice.current.batteryLevel
        battery = charge >= 0 ? Int((charge * 100).rounded()) : nil
        thermal = ProcessInfo.processInfo.thermalState.displayName
        lens = camera.lens.rawValue
        zoom = camera.zoom
        minZoom = camera.minZoom
        maxZoom = camera.maxZoom
        focal = camera.focalLabel
        zoomSpeed = settings.zoomSpeed.rawValue
        focusLocked = camera.focusLocked
        mode = settings.mode.rawValue
        bitrate = settings.bitrate
        stabilization = settings.stabilization.rawValue
        activeStabilization = camera.activeStabilization
        grid = settings.grid
        cross = settings.cross
        safeMargins = settings.safeMargins
        level = settings.level
        rotation = settings.rotation.rawValue
        activeRotation = camera.captureSide.rawValue
        dimmed = camera.dimmed
    }
}

extension ProcessInfo.ThermalState {
    var displayName: String {
        switch self {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

extension CameraModel {
    func applyRemote(_ command: RemoteCommand) async -> String? {
        switch command.action {
        case "start":
            if !isStreaming && !start() { return problem ?? "Camera is busy. Try again." }
        case "stop": if isStreaming { stop() }
        case "lens":
            guard let lens = CameraLens(rawValue: command.value ?? "") else { return "Unknown lens." }
            await selectLens(lens)
            if self.lens != lens { return problem ?? "Lens is busy. Try again." }
        case "zoom":
            guard let number = command.number, number.isFinite else { return "Invalid zoom." }
            setZoom(number)
        case "zoomSpeed":
            guard let speed = ZoomSpeed(rawValue: command.value ?? "") else { return "Invalid zoom speed." }
            settings.zoomSpeed = speed
        case "focus":
            guard previewReady, let x = command.x, let y = command.y,
                  (0...1).contains(x), (0...1).contains(y) else { return "Focus point is unavailable." }
            if !focusFromRemote(x: x, y: y) { return "Wake the iPhone preview before placing a focus point." }
        case "focusLock":
            guard previewReady, let value = command.enabled else { return "Focus lock is unavailable." }
            setFocusLock(value)
        case "mode":
            guard let mode = VideoMode(rawValue: command.value ?? "") else { return "Unknown video mode." }
            settings.mode = mode
        case "bitrate":
            guard let value = command.number, (5...50).contains(value) else { return "Choose 5–50 Mbps." }
            settings.bitrate = Int(value.rounded())
        case "stabilization":
            guard let mode = Stabilization(rawValue: command.value ?? "") else { return "Unknown stabilization." }
            settings.stabilization = mode
        case "rotation":
            guard let side = LandscapeSide(rawValue: command.value ?? "") else { return "Unknown landscape side." }
            settings.rotation = side
        case "flip": settings.rotation = settings.rotation.opposite
        case "dim":
            guard let value = command.enabled, !value || (isStreaming && !isStopping) else {
                return "Start streaming before dimming the phone."
            }
            setDimmed(value)
        case "grid", "cross", "safeMargins", "level":
            guard let value = command.enabled else { return "Invalid guide setting." }
            switch command.action {
            case "grid": settings.grid = value
            case "cross": settings.cross = value
            case "safeMargins": settings.safeMargins = value
            default: settings.level = value
            }
        default: return "Unknown camera action."
        }
        return nil
    }
}
