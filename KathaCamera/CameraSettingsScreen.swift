import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct CameraSettingsScreen: View {
    private enum Page: String, CaseIterable, Identifiable {
        case connection = "Connection", capture = "Capture", guides = "Guides", remote = "Remote"
        var id: Self { self }
    }

    @ObservedObject var camera: CameraModel
    @ObservedObject var remote: RemoteControl
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.connection
    @State private var copied = false
    @State private var addressChoice: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Settings section", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                Form {
                    switch page {
                    case .connection: connectionSections
                    case .capture: captureSections
                    case .guides: guidesSections
                    case .remote: remoteSections
                    }
                }
            }
            .navigationTitle("Camera settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .tint(CameraChrome.mint)
        .task { camera.refreshNetwork() }
    }

    @ViewBuilder private var connectionSections: some View {
        Section("Connection to OBS") {
            Picker("Type", selection: $camera.settings.connection) {
                ForEach(ConnectionKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(camera.isLinkBusy)
            if camera.settings.connection == .cable {
                Text("The companion connects to port 8766 on the phone and relays to OBS on the laptop.")
                    .foregroundStyle(.secondary)
                portRow($camera.settings.usbRelayPort, title: "OBS UDP port")
                    .disabled(camera.isLinkBusy)
                if camera.settings.usbRelayPort != "9000" {
                    Text("Run the companion with --port \(camera.settings.usbRelayPort).")
                }
            } else {
                TextField("Laptop IPv4 address", text: $camera.settings.profile.address)
                    .keyboardType(.decimalPad)
                    .accessibilityLabel("Laptop IPv4 address")
                    .disabled(camera.isLinkBusy)
                if !camera.settings.profile.recent.isEmpty {
                    Menu("Recent laptop addresses") {
                        ForEach(camera.settings.profile.recent, id: \.self) { ip in
                            Button(ip) { camera.settings.profile.address = ip }
                        }
                    }
                    .disabled(camera.isLinkBusy)
                }
                portRow($camera.settings.port, title: "SRT UDP port").disabled(camera.isLinkBusy)
                if let route = camera.route {
                    LabeledContent("Matching phone subnet", value: "\(route.name) · \(route.subnet)")
                } else if !camera.settings.profile.address.isEmpty {
                    Text("No matching phone subnet. Check the adapter and laptop IPv4 in ipconfig.")
                        .foregroundStyle(.orange)
                }
            }
            Button(camera.isTesting ? "Testing…" : "Test connection") {
                camera.testConnection()
            }
            .disabled(camera.isLinkBusy)
            if let result = camera.testResult { Text(result).foregroundStyle(.secondary) }
        }

        if camera.settings.connection != .cable {
            Section("SRT latency") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                    ForEach(LatencyPreset.allCases) { preset in
                        Button {
                            camera.settings.latency = preset.rawValue
                        } label: {
                            Text(preset.title).padding(.horizontal, 12).frame(minHeight: 44)
                                .background(camera.settings.latencyPreset == preset
                                            ? CameraChrome.mint.opacity(0.24) : Color.secondary.opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityAddTraits(camera.settings.latencyPreset == preset ? .isSelected : [])
                    }
                    }
                    .buttonStyle(.plain)
                }
                .disabled(camera.isLinkBusy)
                Stepper("App latency · \(camera.settings.latency) ms",
                        value: $camera.settings.latency, in: 60...2000, step: 10)
                    .disabled(camera.isLinkBusy)
                if let preset = camera.settings.latencyPreset { Text(preset.description) }
                Text("Match OBS to \(camera.settings.latency * 1000) µs. Start with \(camera.settings.obsBuffer) MB Network Buffering.")
                    .foregroundStyle(.secondary)
            }
        }

        Section("OBS Media Source") {
            if let url = camera.settings.listenerURL {
                Text(url).font(.callout.monospaced()).textSelection(.enabled)
                Button(copied ? "Copied" : "Copy OBS URL", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = url
                    copied = true
                }
                .onChange(of: url) { _, _ in copied = false }
            }
            Text("Disable Local File. Set Input Format to mpegts. Enable hardware decoding if it works on your laptop.")
                .foregroundStyle(.secondary)
        }

        Section("Setup") {
            Text(connectionHelp)
            Button("Refresh phone interfaces", systemImage: "arrow.clockwise") { camera.refreshNetwork() }
            if camera.interfaces.isEmpty {
                Text("No active IPv4 interfaces are visible.")
            }
            ForEach(camera.interfaces) { item in
                LabeledContent(item.name, value: "\(item.ip) · \(item.subnet)")
            }
        }
    }

    private func portRow(_ port: Binding<String>, title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("9000", text: port)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }

    private var connectionHelp: String {
        switch camera.settings.connection {
        case .wifi:
            return "1. Join the same trusted network on both devices.\n2. Run ipconfig on Windows and enter the laptop’s Wi-Fi or Ethernet IPv4.\n3. Open the OBS source and allow inbound UDP for its port. Avoid guest Wi-Fi that isolates devices."
        case .cable:
            return "1. Install Apple Devices or iTunes on Windows.\n2. Plug in a USB data cable, unlock the iPhone, and tap Trust.\n3. Run KathaCamUSB.exe and leave it open. Set the OBS source to the UDP URL above, then tap Start here. Personal Hotspot can stay off."
        case .tethering:
            return "1. Install Apple Devices or iTunes. Plug in a USB data cable and tap Trust.\n2. On the phone, enable Personal Hotspot, then return here.\n3. In Windows ipconfig, find the IPv4 address under Apple Mobile Device Ethernet. Enter that address rather than the gateway.\n4. Open the OBS SRT source and start the camera."
        }
    }

    @ViewBuilder private var captureSections: some View {
        Section("Next stream") {
            Picker("Video mode", selection: $camera.settings.mode) {
                ForEach(VideoMode.allCases) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Target bitrate", value: "\(camera.settings.bitrate) Mbps")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([5, 10, 15, 20, 25, 35, 50], id: \.self) { rate in
                        Button("\(rate)") { camera.settings.bitrate = rate }
                            .fontWeight(camera.settings.bitrate == rate ? .bold : .regular)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(camera.settings.bitrate == rate
                                        ? CameraChrome.mint.opacity(0.24) : Color.secondary.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("\(rate) megabits per second")
                            .accessibilityAddTraits(camera.settings.bitrate == rate ? .isSelected : [])
                    }
                }
                .buttonStyle(.plain)
            }
            Slider(value: Binding(get: { Double(camera.settings.bitrate) },
                                  set: { camera.settings.bitrate = Int($0) }), in: 5...50, step: 1)
            .accessibilityLabel("Target video bitrate")
            Text(camera.settings.recommendedBitrate).foregroundStyle(.secondary)
            Toggle("iPhone microphone", isOn: $camera.settings.microphone)
            Text("Mode, target bitrate, and microphone changes apply on the next Start.")
                .foregroundStyle(.secondary)
        }
        Section("Camera controls") {
            Picker("Stabilization", selection: $camera.settings.stabilization) {
                ForEach(Stabilization.allCases) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Active", value: "Stream \(camera.activeStabilization) · Preview \(camera.previewStabReport)")
            Text("Off is best for a tripod. Low uses Apple’s low-latency mode if the lens and format support it. Cinematic adds crop and latency. Unavailable settings fall back to Off.")
                .foregroundStyle(.secondary)
            Picker("Zoom ramp speed", selection: $camera.settings.zoomSpeed) {
                ForEach(ZoomSpeed.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Landscape lock", selection: $camera.settings.rotation) {
                ForEach(LandscapeSide.allCases) { Text($0.rawValue).tag($0) }
            }
            Button("Flip 180°", systemImage: "rotate.right") {
                camera.settings.rotation = camera.settings.rotation.opposite
            }
            LabeledContent("Current orientation", value: camera.captureSide.rawValue)
        }
    }

    @ViewBuilder private var guidesSections: some View {
        Section("Preview guides") {
            Toggle("Rule-of-thirds grid", isOn: $camera.settings.grid)
            Toggle("Centre cross", isOn: $camera.settings.cross)
            Toggle("Safe margins", isOn: $camera.settings.safeMargins)
            Toggle("Horizon level", isOn: $camera.settings.level)
            Text("Guides stay on the phone preview. The horizon turns green within one degree of level.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var remoteSections: some View {
        Section("Browser remote") {
            Toggle("Enable local remote", isOn: Binding(get: { remote.enabled }, set: {
                remote.setEnabled($0, camera: camera)
            }))
            Text("Use a trusted LAN. The PIN is sent over local HTTP. Remote stays off after restart or when you leave the app.")
                .foregroundStyle(.secondary)
            if let error = remote.error { Text(error).foregroundStyle(.orange) }
            if remote.enabled {
                let urls = remote.urls(for: camera)
                if let url = urls.first {
                    let selected = addressChoice.flatMap { urls.contains($0) ? $0 : nil } ?? url
                    if urls.count > 1 {
                        Picker("Interface URL", selection: Binding(get: { selected }, set: { addressChoice = $0 })) {
                            ForEach(urls, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    HStack(spacing: 20) {
                        RemoteQRCode(text: selected)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(selected).font(.callout.monospaced()).textSelection(.enabled)
                            Text("PIN  \(remote.pin)").font(.title3.monospacedDigit()).textSelection(.enabled)
                            Button("Copy remote URL", systemImage: "doc.on.doc") { UIPasteboard.general.string = selected }
                        }
                    }
                } else {
                    Text("Waiting for a usable LAN IPv4 address. Join Wi-Fi or tethering, then refresh.")
                }
                Button("Refresh phone interfaces") { camera.refreshNetwork() }
            }
        }
    }
}

private struct RemoteQRCode: View {
    let text: String
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .accessibilityLabel("QR code for browser remote")
            }
        }
        .frame(width: 112, height: 112)
        .padding(8)
        .background(.white)
        .task(id: text) {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            if let output = filter.outputImage {
                image = CIContext().createCGImage(output, from: output.extent)
            }
        }
    }
}
