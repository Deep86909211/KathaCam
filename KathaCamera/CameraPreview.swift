import AVFoundation
import SwiftUI
import UIKit

struct PreviewFocusMap: Equatable {
    let origin: CGPoint
    let right: CGPoint
    let bottom: CGPoint

    func convert(x: Double, y: Double) -> CGPoint {
        let px = CGFloat(x)
        let py = CGFloat(y)
        let u = origin.x + px * (right.x - origin.x) + py * (bottom.x - origin.x)
        let v = origin.y + px * (right.y - origin.y) + py * (bottom.y - origin.y)
        return CGPoint(x: max(0, min(1, u)), y: max(0, min(1, v)))
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let showVideo: Bool
    let zoom: Double
    let side: LandscapeSide
    let stabilization: AVCaptureVideoStabilizationMode
    let focus: (CGPoint, Bool) -> Void
    let onZoom: (Double) -> Void
    let onOrientation: (UIInterfaceOrientation) -> Void
    let onStabilization: (String) -> Void
    let onFocusMap: (PreviewFocusMap, LandscapeSide) -> Void

    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewSurface, context: Context) {
        view.focus = focus
        view.zoom = zoom
        view.onZoom = onZoom
        view.side = side
        view.stabilization = stabilization
        view.onOrientation = onOrientation
        view.onStabilization = onStabilization
        view.onFocusMap = onFocusMap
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
    var onZoom: ((Double) -> Void)?
    var onOrientation: ((UIInterfaceOrientation) -> Void)?
    var onStabilization: ((String) -> Void)?
    var onFocusMap: ((PreviewFocusMap, LandscapeSide) -> Void)?
    var side = LandscapeSide.right
    var stabilization = AVCaptureVideoStabilizationMode.off
    var zoom = 1.0
    private var pinchStart = 1.0
    private var reportedOrientation: UIInterfaceOrientation?
    private var stabilizationObservation: NSKeyValueObservation?
    private var lastFocusMap: PreviewFocusMap?
    private var focusMapSide: LandscapeSide?
    private weak var reportedConnection: AVCaptureConnection?
    private var reticle: CAShapeLayer?
    private var resetReticle: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTap(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(focusHold(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchZoom(_:)))
        hold.minimumPressDuration = 0.45
        tap.require(toFail: hold)
        addGestureRecognizer(tap)
        addGestureRecognizer(hold)
        addGestureRecognizer(pinch)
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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        orientPreview()
    }

    func orientPreview() {
        if let orientation = window?.windowScene?.interfaceOrientation,
           orientation.isLandscape, orientation != reportedOrientation {
            reportedOrientation = orientation
            DispatchQueue.main.async { [weak self] in self?.onOrientation?(orientation) }
        }
        guard let connection = previewLayer.connection else {
            stabilizationObservation = nil
            reportedConnection = nil
            return
        }
        if connection.isVideoOrientationSupported, connection.videoOrientation != side.video {
            connection.videoOrientation = side.video
            reticle?.removeFromSuperlayer()
        }
        if connection.isVideoStabilizationSupported, connection.preferredVideoStabilizationMode != stabilization {
            connection.preferredVideoStabilizationMode = stabilization
        }
        if reportedConnection !== connection {
            reportedConnection = connection
            stabilizationObservation = connection.observe(\.activeVideoStabilizationMode, options: [.initial, .new]) {
                [weak self] observed, _ in
                let label = Stabilization.label(observed.activeVideoStabilizationMode)
                DispatchQueue.main.async { [weak self] in self?.onStabilization?(label) }
            }
        }
        if bounds.width > 0, bounds.height > 0 {
            let frame = AVMakeRect(aspectRatio: CGSize(width: 16, height: 9), insideRect: bounds)
            let map = PreviewFocusMap(
                origin: previewLayer.captureDevicePointConverted(fromLayerPoint: frame.origin),
                right: previewLayer.captureDevicePointConverted(fromLayerPoint: CGPoint(x: frame.maxX, y: frame.minY)),
                bottom: previewLayer.captureDevicePointConverted(fromLayerPoint: CGPoint(x: frame.minX, y: frame.maxY))
            )
            if map != lastFocusMap || focusMapSide != side {
                let appliedSide = side
                lastFocusMap = map
                focusMapSide = appliedSide
                DispatchQueue.main.async { [weak self] in self?.onFocusMap?(map, appliedSide) }
            }
        }
    }

    @objc private func pinchZoom(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began: pinchStart = zoom
        case .changed: onZoom?(pinchStart * Double(gesture.scale))
        default: break
        }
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
