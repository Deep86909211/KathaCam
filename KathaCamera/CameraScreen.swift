import Combine
import SwiftUI
import UIKit

struct CameraScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = CameraModel()
    @StateObject private var remote = RemoteControl()
    @StateObject private var horizon = HorizonMonitor()
    @State private var settingsOpen = false
    @State private var battery: Float = -1
    @State private var thermal = ProcessInfo.processInfo.thermalState

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            viewfinder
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
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(model.dimmed ? .hidden : .automatic)
        .sheet(isPresented: $settingsOpen) { CameraSettingsScreen(camera: model, remote: remote) }
        .task {
            if scenePhase == .active { await activate() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await activate() }
            } else if phase == .background {
                remote.stop()
                horizon.stop()
                model.enterBackground()
                UIDevice.current.isBatteryMonitoringEnabled = false
            }
        }
        .onChange(of: model.settings.level) { _, _ in refreshLevel() }
        .onChange(of: model.captureSide) { _, _ in refreshLevel() }
        .onChange(of: model.dimmed) { _, dimmed in
            if dimmed { settingsOpen = false }
            refreshLevel()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(
            for: ProcessInfo.thermalStateDidChangeNotification
        ).receive(on: DispatchQueue.main)) { _ in
            thermal = ProcessInfo.processInfo.thermalState
        }
    }

    private var viewfinder: some View {
        CameraPreview(session: model.camera.session,
                      showVideo: model.previewReady && !model.dimmed,
                      zoom: model.zoom, side: model.captureSide,
                      stabilization: model.previewStabilization,
                      focus: model.focus, onZoom: model.setZoom,
                      onOrientation: model.sceneOrientationChanged,
                      onStabilization: model.reportPreviewStabilization,
                      onFocusMap: model.storeFocusMap)
            .overlay {
                if !model.dimmed {
                    PreviewGuides(settings: model.settings, tilt: horizon.tilt)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .accessibilityHidden(model.dimmed)
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(model.status.rawValue).fontWeight(.semibold)
                    if let rate = model.sendRate, let target = model.streamTarget {
                        Text("\(rate, specifier: "%.1f") / \(target) Mbps").monospacedDigit()
                    }
                    if let rtt = model.rtt { Text("\(rtt, specifier: "%.0f") ms RTT") }
                }
                .cameraRail()
                Spacer(minLength: 4)
                HStack(spacing: 9) {
                    Label(battery < 0 ? "—" : "\(Int((battery * 100).rounded()))%", systemImage: "battery.75percent")
                    Label(thermal.displayName, systemImage: "thermometer.medium")
                        .foregroundStyle(isHot ? .orange : .white)
                }
                .cameraRail()
                icon("gearshape", label: "Camera settings") {
                    model.refreshNetwork()
                    settingsOpen = true
                }
            }
            Spacer(minLength: 0)
            if isHot {
                statusHint(thermal == .critical
                           ? "Phone is very hot. Stop and let it cool."
                           : "Phone is hot. Try blackout mode and 1080p30.", color: .orange)
            }
            if let problem = model.problem {
                statusHint(problem, color: .white)
            }
            bottomRail
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var bottomRail: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(CameraLens.allCases) { lens in
                    Button {
                        Task { await model.selectLens(lens) }
                    } label: {
                        if model.lens == lens { Label(lens.rawValue, systemImage: "checkmark") }
                        else { Text(lens.rawValue) }
                    }
                }
            } label: {
                Label(model.lens.rawValue, systemImage: "camera.aperture")
                    .cameraRail()
            }
            .accessibilityLabel("Camera lens, \(model.lens.rawValue)")
            .disabled(model.isConfiguring || model.isStopping)
            if model.maxZoom > model.minZoom {
                HStack(spacing: 2) {
                    ZoomHoldButton(symbol: "minus", label: "Zoom out") {
                        model.beginZoomHold(-1)
                    } stop: { model.endZoomHold() }
                    Slider(value: zoomPosition, in: 0...1)
                        .accessibilityLabel("Lens zoom")
                        .frame(minWidth: 48, idealWidth: 85, maxWidth: 115)
                    ZoomHoldButton(symbol: "plus", label: "Zoom in") {
                        model.beginZoomHold(1)
                    } stop: { model.endZoomHold() }
                }
                .background(CameraChrome.rail, in: RoundedRectangle(cornerRadius: 10))
                Button {
                    model.setZoom(1)
                } label: {
                    VStack(spacing: 0) {
                        Text("\(model.zoom, specifier: "%.1f")×").fontWeight(.semibold)
                        if !model.focalLabel.isEmpty { Text(model.focalLabel).font(.caption) }
                    }
                    .monospacedDigit()
                    .cameraRail()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset lens zoom to one times")
            }
            Spacer(minLength: 0)
            if model.isStreaming {
                icon("moon.fill", label: "Black out phone") { model.setDimmed(true) }
                    .disabled(model.isStopping)
            }
            Button {
                if model.isStreaming { model.stop() }
                else if !model.start(), model.problem != nil { settingsOpen = true }
            } label: {
                Label(model.isStopping ? "Stopping…" : model.isStreaming ? "Stop" : "Start",
                      systemImage: model.isStreaming ? "stop.fill" : "play.fill")
                    .fontWeight(.bold)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 45)
                    .foregroundStyle(model.isStreaming ? .white : Color.black)
                    .background(model.isStreaming ? Color(red: 0.64, green: 0.15, blue: 0.16) : CameraChrome.mint,
                                in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping || model.isTesting || (!model.isStreaming && model.isConfiguring))
        }
    }

    private func icon(_ glyph: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: glyph).frame(width: 44, height: 44)
                .background(CameraChrome.rail, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func statusHint(_ text: String, color: Color) -> some View {
        Text(text)
            .multilineTextAlignment(.center)
            .foregroundStyle(color)
            .cameraRail()
    }

    private var isHot: Bool { thermal == .serious || thermal == .critical }

    private var zoomPosition: Binding<Double> {
        Binding(get: {
            let span = log(model.maxZoom / model.minZoom)
            return span > 0 ? max(0, min(1, log(model.zoom / model.minZoom) / span)) : 0
        }, set: { position in
            model.setZoom(model.minZoom * pow(model.maxZoom / model.minZoom, position))
        })
    }

    private var statusColor: Color {
        switch model.status {
        case .disconnected: return .gray
        case .searching, .connecting, .waiting, .waitingUSB: return .yellow
        case .live: return CameraChrome.mint
        }
    }

    private func activate() async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        battery = UIDevice.current.batteryLevel
        thermal = ProcessInfo.processInfo.thermalState
        await model.activate()
        refreshLevel()
    }

    private func refreshLevel() {
        horizon.update(enabled: model.settings.level && !model.dimmed && scenePhase == .active,
                       side: model.captureSide)
    }
}

enum CameraChrome {
    static let rail = Color(red: 0.07, green: 0.11, blue: 0.10).opacity(0.94)
    static let mint = Color(red: 0.65, green: 0.91, blue: 0.75)
}

private extension View {
    func cameraRail() -> some View {
        padding(.horizontal, 9)
            .frame(minHeight: 44)
            .background(CameraChrome.rail, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ZoomHoldButton: View {
    let symbol: String
    let label: String
    let start: () -> Void
    let stop: () -> Void
    @GestureState private var down = false

    var body: some View {
        Image(systemName: symbol)
            .frame(width: 44, height: 44)
            .background(down ? Color.white.opacity(0.15) : .clear)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
            .onChange(of: down) { _, pressed in
                if pressed { start() } else { stop() }
            }
            .onDisappear { if down { stop() } }
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                start()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(95))
                    stop()
                }
            }
    }
}
