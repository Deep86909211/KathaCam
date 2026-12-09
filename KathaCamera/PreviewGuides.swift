import CoreMotion
import SwiftUI

@MainActor
final class HorizonMonitor: ObservableObject {
    @Published private(set) var tilt: Double?
    private let motion = CMMotionManager()
    private var sample: Task<Void, Never>?

    func update(enabled: Bool, side: LandscapeSide) {
        stop()
        guard enabled, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates()
        sample = Task {
            while !Task.isCancelled {
                if let gravity = motion.deviceMotion?.gravity, hypot(gravity.x, gravity.y) > 0.35 {
                    let sign = side == .left ? -1.0 : 1.0
                    let degrees = (atan2(sign * gravity.y, abs(gravity.x)) * 1800 / .pi).rounded() / 10
                    if degrees != tilt { tilt = degrees }
                } else if tilt != nil {
                    tilt = nil
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            }
        }
    }

    func stop() {
        sample?.cancel()
        sample = nil
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        if tilt != nil { tilt = nil }
    }
}

struct PreviewGuides: View {
    let settings: CameraSettings
    let tilt: Double?

    var body: some View {
        Canvas { context, size in
            var path = Path()
            if settings.grid {
                let fractions: [CGFloat] = [1.0 / 3, 2.0 / 3]
                for fraction in fractions {
                    let x = size.width * fraction
                    let y = size.height * fraction
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
            }
            if settings.cross {
                let x = size.width / 2
                let y = size.height / 2
                path.move(to: CGPoint(x: x - 10, y: y))
                path.addLine(to: CGPoint(x: x + 10, y: y))
                path.move(to: CGPoint(x: x, y: y - 10))
                path.addLine(to: CGPoint(x: x, y: y + 10))
            }
            context.stroke(path, with: .color(.white.opacity(0.5)), lineWidth: 1)
            if settings.safeMargins {
                let box = CGRect(origin: .zero, size: size)
                    .insetBy(dx: size.width * 0.05, dy: size.height * 0.05)
                context.stroke(Path(box), with: .color(.white.opacity(0.65)),
                               style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            }
        }
        .overlay(alignment: .top) {
            if settings.level {
                VStack(spacing: 5) {
                    Capsule().fill(isLevel ? Color.green : Color.white)
                        .frame(width: 44, height: 2)
                        .rotationEffect(.degrees(max(-35, min(35, tilt ?? 0))))
                    Text(tilt.map { String(format: "%+.1f°", $0) } ?? "Level unavailable")
                        .font(.callout.monospacedDigit())
                }
                .padding(8)
                .foregroundStyle(isLevel ? Color.green : Color.white)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                .padding(.top, 62)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var isLevel: Bool { tilt.map { abs($0) <= 1 } ?? false }
}
