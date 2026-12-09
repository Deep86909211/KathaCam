import AVFoundation
import SwiftUI
import UIKit

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let showVideo: Bool
    let focus: (CGPoint, Bool) -> Void

    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewSurface, context: Context) {
        view.focus = focus
        let visibleSession = showVideo ? session : nil
        if view.previewLayer.session !== visibleSession {
            view.previewLayer.session = visibleSession
        }
        view.orientPreview()
    }
}

final class PreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var focus: ((CGPoint, Bool) -> Void)?
    private var reticle: CAShapeLayer?
    private var resetReticle: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTap(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(focusHold(_:)))
        hold.minimumPressDuration = 0.45
        tap.require(toFail: hold)
        addGestureRecognizer(tap)
        addGestureRecognizer(hold)
        isAccessibilityElement = true
        accessibilityLabel = "Camera preview"
        accessibilityHint = "Tap to focus or hold to lock focus and exposure."
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Camera preview is created programmatically.") }

    override func layoutSubviews() {
        super.layoutSubviews()
        orientPreview()
    }

    func orientPreview() {
        guard let connection = previewLayer.connection, connection.isVideoOrientationSupported else { return }
        connection.videoOrientation = .landscapeRight
    }

    @objc private func focusTap(_ gesture: UITapGestureRecognizer) {
        applyFocus(at: gesture.location(in: self), lock: false)
    }

    @objc private func focusHold(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        applyFocus(at: gesture.location(in: self), lock: true)
    }

    private func applyFocus(at point: CGPoint, lock: Bool) {
        guard previewLayer.connection != nil else { return }
        focus?(previewLayer.captureDevicePointConverted(fromLayerPoint: point), lock)
        resetReticle?.cancel()
        reticle?.removeFromSuperlayer()
        let outline = CAShapeLayer()
        let rect = CGRect(x: point.x - 23, y: point.y - 23, width: 46, height: 46)
        outline.path = UIBezierPath(roundedRect: rect, cornerRadius: 7).cgPath
        outline.lineWidth = lock ? 3 : 2
        outline.strokeColor = UIColor.systemYellow.cgColor
        outline.fillColor = UIColor.clear.cgColor
        layer.addSublayer(outline)
        reticle = outline
        if !lock {
            let reset = DispatchWorkItem { [weak outline] in outline?.removeFromSuperlayer() }
            resetReticle = reset
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: reset)
        }
    }
}
