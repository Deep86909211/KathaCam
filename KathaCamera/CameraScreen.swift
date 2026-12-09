import Combine
import SwiftUI
import UIKit

struct CameraScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = CameraModel()
    @AppStorage("laptopIP") private var laptopIP = ""
    @AppStorage("port") private var port = "9000"
    @AppStorage("latency") private var latency = 200
    @AppStorage("mode") private var mode = VideoMode.hd60
    @AppStorage("bitrate") private var bitrate = 25
    @AppStorage("microphone") private var microphone = false
    @State private var settingsOpen = false
    @State private var battery: Float = -1
    @State private var thermal = ProcessInfo.processInfo.thermalState

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.camera.session,
                          showVideo: model.previewReady && !model.dimmed) { point, lock in
                model.camera.focus(at: point, lock: lock)
            }
            .ignoresSafeArea()
            .accessibilityHidden(model.dimmed)

            if model.dimmed {
                Button {
                    model.setDimmed(false)
                } label: {
                    Color.black.ignoresSafeArea().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Restore camera controls")
            } else {
                controls
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(model.dimmed ? .hidden : .automatic)
        .sheet(isPresented: $settingsOpen) { settings }
        .task {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshBattery()
            if scenePhase == .active { await model.activate() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                UIDevice.current.isBatteryMonitoringEnabled = true
                refreshBattery()
                thermal = ProcessInfo.processInfo.thermalState
                Task { await model.activate() }
            } else if phase == .background {
                model.enterBackground()
                UIDevice.current.isBatteryMonitoringEnabled = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            refreshBattery()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: ProcessInfo.thermalStateDidChangeNotification
        ).receive(on: DispatchQueue.main)) { _ in
            thermal = ProcessInfo.processInfo.thermalState
        }
    }

    private var controls: some View {
        VStack {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(model.status.rawValue).fontWeight(.semibold)
                    if let rate = model.sendRate {
                        Text("\(rate, specifier: "%.1f") Mbps").monospacedDigit()
                            .accessibilityLabel("Sending \(rate, specifier: "%.1f") megabits per second")
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(.black.opacity(0.78), in: Capsule())
                Spacer()
                Label(battery >= 0 ? "\(Int((battery * 100).rounded()))%" : "—", systemImage: "battery.75percent")
                    .padding(9)
                    .background(.black.opacity(0.78), in: Capsule())
                Button {
                    settingsOpen = true
                } label: {
                    Image(systemName: "gearshape").frame(width: 46, height: 44)
                        .background(.black.opacity(0.78), in: Capsule())
                }
                .accessibilityLabel("Stream settings")
                .disabled(model.isStreaming || model.isConfiguring)
            }
            Spacer()
            if thermal == .serious || thermal == .critical {
                message(thermal == .critical
                        ? "Phone is very hot. Stop and let it cool."
                        : "Phone is getting hot. Try 1080p30 or lower the bitrate.",
                        icon: "thermometer.high", color: .orange)
            }
            if let problem = model.problem {
                message(problem, icon: "exclamationmark.circle", color: .white)
            }
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Menu {
                        ForEach(CameraLens.allCases) { lens in
                            Button {
                                Task { await model.selectLens(lens) }
                            } label: {
                                if lens == model.lens { Label(lens.rawValue, systemImage: "checkmark") }
                                else { Text(lens.rawValue) }
                            }
                        }
                    } label: {
                        Label(model.lens.rawValue, systemImage: "camera.aperture")
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(.black.opacity(0.78), in: Capsule())
                    }
                    .accessibilityLabel("Camera lens, \(model.lens.rawValue)")
                    .disabled(model.isConfiguring || model.isStopping || model.status == .connecting)
                    if model.maxZoom > 1 {
                        HStack(spacing: 9) {
                            Text("\(model.zoom, specifier: "%.1f")×").monospacedDigit()
                            Slider(value: Binding(get: { model.zoom }, set: model.setZoom),
                                   in: 1...model.maxZoom)
                            .tint(.white)
                            .accessibilityLabel("Lens zoom")
                        }
                        .padding(.horizontal, 12)
                        .frame(width: 180, height: 44)
                        .background(.black.opacity(0.78), in: Capsule())
                        .disabled(model.isConfiguring || model.isStopping)
                    }
                }
                Spacer(minLength: 0)
                if model.isStreaming {
                    Button {
                        model.setDimmed(true)
                    } label: {
                        Image(systemName: "moon.fill")
                            .frame(width: 46, height: 48)
                            .background(.black.opacity(0.78), in: Capsule())
                    }
                    .accessibilityLabel("Black out the display")
                    .disabled(model.isStopping || model.isConfiguring)
                }
                Button(action: streamButton) {
                    Label(model.isStopping ? "Stopping…" : model.isStreaming ? "Stop" : "Start",
                          systemImage: model.isStreaming ? "stop.fill" : "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 22)
                        .frame(minHeight: 48)
                        .background(model.isStreaming ? Color.red : Color(red: 0.03, green: 0.35, blue: 0.23),
                                    in: Capsule())
                }
                .disabled(model.isStopping || (!model.isStreaming && model.isConfiguring))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch model.status {
        case .disconnected: return .gray
        case .connecting: return .yellow
        case .live: return .green
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("OBS connection") {
                    TextField("Laptop IPv4 address", text: $laptopIP)
                        .keyboardType(.decimalPad)
                        .textContentType(.none)
                        .accessibilityLabel("Laptop IPv4 address")
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("9000", text: $port)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Port")
                    }
                    Stepper("Latency · \(latency) ms", value: $latency, in: 60...2000, step: 10)
                }
                Section("Capture") {
                    Picker("Video mode", selection: $mode) {
                        ForEach(VideoMode.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    Stepper("Video bitrate · \(bitrate) Mbps", value: $bitrate, in: 5...50)
                    Slider(value: Binding(get: { Double(bitrate) }, set: { bitrate = Int($0) }),
                           in: 5...50, step: 1)
                    .accessibilityLabel("Target video bitrate")
                    Toggle("iPhone microphone", isOn: $microphone)
                }
            }
            .navigationTitle("Stream settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { settingsOpen = false }
                }
            }
        }
    }

    private func message(_ text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .foregroundStyle(color)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.88), in: Capsule())
    }

    private func streamButton() {
        if model.isStreaming {
            model.stop()
            return
        }
        guard let url = StreamConfiguration.callerURL(ip: laptopIP, port: port, latency: latency) else {
            model.problem = "Enter the laptop’s IPv4 address and a port between 1 and 65535."
            settingsOpen = true
            return
        }
        model.start(.init(address: url, mode: mode, bitrate: bitrate, microphone: microphone))
    }

    private func refreshBattery() { battery = UIDevice.current.batteryLevel }
}
