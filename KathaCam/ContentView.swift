import SwiftUI
import UIKit

struct PreviewView: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var controller = StreamController()

    @AppStorage("laptopIP") private var laptopIP: String = ""
    @AppStorage("srtPort") private var srtPort: Int = 9000
    @AppStorage("latencyMs") private var latencyMs: Int = 200
    @AppStorage("videoMode") private var videoModeRaw: String = VideoMode.hd60.rawValue
    @AppStorage("bitrateMbps") private var bitrateMbps: Double = 25
    @AppStorage("micEnabled") private var micEnabled: Bool = false

    @State private var showSettings = false
    @State private var dimmed = false
    @State private var focusPoint: CGPoint?

    private var videoMode: VideoMode {
        VideoMode(rawValue: videoModeRaw) ?? .hd60
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                PreviewView(view: controller.previewView)
                    .ignoresSafeArea()
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                let point = CGPoint(
                                    x: value.location.x / max(geo.size.width, 1),
                                    y: value.location.y / max(geo.size.height, 1)
                                )
                                focusPoint = value.location
                                controller.focus(at: point, lock: false)
                            }
                    )
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.6)
                            .onEnded { _ in
                                // Long-press locks focus/exposure at the last tap point (or centre).
                                let normalized: CGPoint
                                if let focusPoint {
                                    normalized = CGPoint(
                                        x: focusPoint.x / max(geo.size.width, 1),
                                        y: focusPoint.y / max(geo.size.height, 1)
                                    )
                                } else {
                                    normalized = CGPoint(x: 0.5, y: 0.5)
                                }
                                controller.focus(at: normalized, lock: true)
                            }
                    )

                if let focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(controller.focusLocked ? Color.orange : Color.yellow, lineWidth: 2)
                        .frame(width: 70, height: 70)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
            }

            VStack {
                topBar
                Spacer()
                if let error = controller.errorText {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.red.opacity(0.85))
                        .cornerRadius(8)
                        .padding(.horizontal)
                }
                controls
            }
            .padding()

            if dimmed {
                Color.black
                    .ignoresSafeArea()
                    .overlay(
                        VStack(spacing: 8) {
                            Text(controller.state == .live ? "● LIVE" : controller.statusText)
                                .foregroundColor(.red)
                                .font(.headline)
                            Text("Screen dimmed to save battery. Tap anywhere to wake.")
                                .foregroundColor(.gray)
                                .font(.footnote)
                        }
                    )
                    .onTapGesture { dimmed = false }
            }
        }
        .task {
            await controller.setup(mode: videoMode, bitrateMbps: bitrateMbps, micEnabled: micEnabled)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(
                laptopIP: $laptopIP,
                srtPort: $srtPort,
                latencyMs: $latencyMs,
                videoModeRaw: $videoModeRaw,
                bitrateMbps: $bitrateMbps,
                micEnabled: $micEnabled,
                onApply: {
                    Task {
                        await controller.applySettings(
                            mode: videoMode,
                            bitrateMbps: bitrateMbps,
                            micEnabled: micEnabled
                        )
                    }
                }
            )
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 12, height: 12)
                Text(controller.statusText)
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.55))
            .cornerRadius(10)

            Text("\(videoMode.rawValue) · \(Int(bitrateMbps)) Mbps")
                .font(.subheadline)
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.55))
                .cornerRadius(10)

            Spacer()

            if controller.thermalWarning {
                Label("Phone hot!", systemImage: "thermometer.high")
                    .font(.subheadline.bold())
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.55))
                    .cornerRadius(10)
            }

            if controller.batteryPercent >= 0 {
                Label("\(controller.batteryPercent)%", systemImage: "battery.75")
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.55))
                    .cornerRadius(10)
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .foregroundColor(.white)
                    .padding(10)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Circle())
            }
        }
    }

    private var statusColor: Color {
        switch controller.state {
        case .live: return .red
        case .connecting, .reconnecting: return .orange
        case .idle: return .gray
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ForEach(Lens.allCases) { lens in
                    Button(lens.rawValue) {
                        Task { await controller.switchLens(lens, mode: videoMode) }
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(controller.currentLens == lens ? .black : .white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(controller.currentLens == lens ? Color.yellow : Color.black.opacity(0.55))
                    .cornerRadius(10)
                }

                if controller.focusLocked {
                    Button("Unlock Focus") {
                        controller.unlockFocusExposure()
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.85))
                    .cornerRadius(10)
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundColor(.white)
                Slider(
                    value: Binding(
                        get: { controller.zoom },
                        set: { controller.setZoom($0) }
                    ),
                    in: 1...10
                )
                Image(systemName: "plus.magnifyingglass")
                    .foregroundColor(.white)
                Text(String(format: "%.1fx", controller.zoom))
                    .foregroundColor(.white)
                    .font(.subheadline.monospacedDigit())
                    .frame(width: 44)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.55))
            .cornerRadius(10)

            HStack(spacing: 14) {
                Button {
                    dimmed = true
                } label: {
                    Label("Dim Screen", systemImage: "moon.fill")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background(Color.gray.opacity(0.8))
                        .cornerRadius(14)
                }

                Button {
                    if controller.isStreaming {
                        controller.stopStreaming()
                    } else {
                        controller.startStreaming(
                            host: laptopIP,
                            port: srtPort,
                            latencyMs: latencyMs,
                            mode: videoMode,
                            bitrateMbps: bitrateMbps,
                            micEnabled: micEnabled
                        )
                    }
                } label: {
                    Text(controller.isStreaming ? "STOP" : "START STREAM")
                        .font(.title3.bold())
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(controller.isStreaming ? Color.red : Color.green)
                        .cornerRadius(14)
                }
            }
        }
    }
}

struct SettingsView: View {
    @Binding var laptopIP: String
    @Binding var srtPort: Int
    @Binding var latencyMs: Int
    @Binding var videoModeRaw: String
    @Binding var bitrateMbps: Double
    @Binding var micEnabled: Bool
    var onApply: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("OBS Laptop (SRT)") {
                    TextField("Laptop IP address (example 172.20.10.2)", text: $laptopIP)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()
                    Stepper("Port: \(srtPort)", value: $srtPort, in: 1024...65535)
                    Stepper("Latency: \(latencyMs) ms", value: $latencyMs, in: 50...2000, step: 50)
                    Text("In OBS, add a Media Source, uncheck Local File, set Input Format to mpegts, and paste:\nsrt://0.0.0.0:\(srtPort)?mode=listener&latency=\(latencyMs * 1000)")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("Video") {
                    Picker("Resolution / FPS", selection: $videoModeRaw) {
                        ForEach(VideoMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Bitrate: \(Int(bitrateMbps)) Mbps")
                        Slider(value: $bitrateMbps, in: 5...50, step: 1)
                        Text("25 Mbps is plenty for 1080p60 on a cable. Use less on Wi-Fi.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Section("Audio") {
                    Toggle("iPhone mic audio", isOn: $micEnabled)
                    Text("Keep OFF when stream audio comes from your mixer.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("KathaCam Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onApply()
                        dismiss()
                    }
                }
            }
        }
    }
}
