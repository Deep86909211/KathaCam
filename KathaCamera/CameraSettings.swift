import AVFoundation
import Foundation
import UIKit

enum ConnectionKind: String, Codable, CaseIterable, Identifiable {
    case wifi = "Wi-Fi"
    case cable = "USB cable"
    case tethering = "USB tethering"
    var id: Self { self }
}

enum LatencyPreset: Int, Codable, CaseIterable, Identifiable {
    case ultraLow = 80, low = 120, balanced = 200, stable = 350
    var id: Self { self }

    var title: String {
        switch self {
        case .ultraLow: return "Ultra-low"
        case .low: return "Low"
        case .balanced: return "Balanced"
        case .stable: return "Stable"
        }
    }

    var description: String {
        switch self {
        case .ultraLow: return "Clean cable or quiet LAN. Least recovery time."
        case .low: return "Wired or strong Wi-Fi. Test for stutter."
        case .balanced: return "Starting point for a long stream."
        case .stable: return "Busy Wi-Fi. More recovery time and more delay."
        }
    }

    var obsBuffer: Int { rawValue < 200 ? 0 : 2 }
    var videoQueue: Int { rawValue < 200 ? 1 : 2 }
}

enum Stabilization: String, Codable, CaseIterable, Identifiable {
    case off = "Off", low = "Low", standard = "Standard", cinematic = "Cinematic"
    var id: Self { self }

    func mode(for format: AVCaptureDevice.Format) -> AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .low:
            if #available(iOS 26.0, *), format.isVideoStabilizationModeSupported(.lowLatency) {
                return .lowLatency
            }
            return .off
        case .standard:
            return format.isVideoStabilizationModeSupported(.standard) ? .standard : .off
        case .cinematic:
            return format.isVideoStabilizationModeSupported(.cinematic) ? .cinematic : .off
        }
    }

    static func label(_ mode: AVCaptureVideoStabilizationMode) -> String {
        if #available(iOS 26.0, *), mode == .lowLatency { return "Low" }
        switch mode {
        case .off: return "Off"
        case .standard: return "Standard"
        case .cinematic: return "Cinematic"
        default: return "Mode \(mode.rawValue)"
        }
    }
}

enum ZoomSpeed: String, Codable, CaseIterable, Identifiable {
    case slow = "Slow", normal = "Normal", fast = "Fast"
    var id: Self { self }
    var ramp: Float {
        switch self {
        case .slow: return 1.5
        case .normal: return 3
        case .fast: return 6
        }
    }
}

enum LandscapeSide: String, Codable, CaseIterable, Identifiable {
    case left = "Left", right = "Right"
    var id: Self { self }
    var opposite: Self { self == .left ? .right : .left }
    var mask: UIInterfaceOrientationMask { self == .left ? .landscapeLeft : .landscapeRight }
    var video: AVCaptureVideoOrientation { self == .left ? .landscapeLeft : .landscapeRight }
}

struct LaptopProfile: Codable, Equatable {
    var address = ""
    var recent: [String] = []
    var port = "9000"
    var latency = LatencyPreset.balanced.rawValue

    mutating func remember(_ ip: String) {
        address = ip
        recent.removeAll { $0 == ip }
        recent.insert(ip, at: 0)
        recent = Array(recent.prefix(5))
    }
}

struct CameraSettings: Codable, Equatable {
    static let key = "cameraSettings.v2"
    var connection = ConnectionKind.wifi
    var wifi = LaptopProfile()
    var tethering = LaptopProfile()
    var usbRelayPort = "9000"
    var mode = VideoMode.hd60
    var bitrate = 25
    var microphone = false
    var stabilization = Stabilization.off
    var zoomSpeed = ZoomSpeed.normal
    var rotation = LandscapeSide.right
    var grid = false
    var cross = false
    var safeMargins = false
    var level = false

    var profile: LaptopProfile {
        get { connection == .wifi ? wifi : tethering }
        set {
            switch connection {
            case .wifi: wifi = newValue
            case .tethering: tethering = newValue
            case .cable: break
            }
        }
    }

    var port: String {
        get { profile.port }
        set { profile.port = newValue }
    }
    var latency: Int {
        get { profile.latency }
        set { profile.latency = newValue }
    }

    var usbPortNumber: Int? {
        guard let value = Int(usbRelayPort), (1...65535).contains(value) else { return nil }
        return value
    }

    var portNumber: Int? {
        guard let value = Int(port), (1...65535).contains(value) else { return nil }
        return value
    }

    var latencyPreset: LatencyPreset? { LatencyPreset(rawValue: latency) }
    var videoQueue: Int { latencyPreset?.videoQueue ?? (latency < 200 ? 1 : 2) }
    var obsBuffer: Int { latencyPreset?.obsBuffer ?? (latency < 200 ? 0 : 2) }
    var listenerURL: String? {
        if connection == .cable {
            guard let usbPortNumber else { return nil }
            return "udp://127.0.0.1:\(usbPortNumber)?fifo_size=2048&overrun_nonfatal=1"
        }
        guard let portNumber else { return nil }
        return "srt://0.0.0.0:\(portNumber)?mode=listener&latency=\(latency * 1000)&timeout=5000000"
    }

    var recommendedBitrate: String {
        let range: String
        switch (mode, connection) {
        case (.hd30, .wifi): range = "8–12"
        case (.hd30, .cable), (.hd30, .tethering): range = "10–15"
        case (.hd60, .wifi): range = "12–20"
        case (.hd60, .cable), (.hd60, .tethering): range = "15–25"
        case (.uhd30, .wifi): range = "20–30"
        case (.uhd30, .cable), (.uhd30, .tethering): range = "25–35"
        case (.uhd60, .wifi): range = "30–40"
        case (.uhd60, .cable), (.uhd60, .tethering): range = "35–50"
        }
        return "\(mode.rawValue) over \(connection.rawValue) · start at \(range) Mbps."
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        var settings = Self()
        settings.wifi.address = defaults.string(forKey: "laptopIP") ?? ""
        settings.port = defaults.string(forKey: "port") ?? settings.port
        if let value = defaults.object(forKey: "latency") as? Int, (60...2000).contains(value) {
            settings.latency = value
        }
        if let raw = defaults.string(forKey: "mode"), let value = VideoMode(rawValue: raw) {
            settings.mode = value
        }
        if let value = defaults.object(forKey: "bitrate") as? Int, (5...50).contains(value) {
            settings.bitrate = value
        }
        settings.microphone = defaults.bool(forKey: "microphone")
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
