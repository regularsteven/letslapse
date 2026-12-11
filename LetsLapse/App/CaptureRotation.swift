import AVFoundation
#if os(iOS)
import UIKit
#endif

/// Rotation, in one place (#44, 2026-12-10).
///
/// Every camera surface used to answer "which way up?" for itself, with
/// iPhone assumptions: the preview from the window scene's interface
/// orientation, capture tagging from `UIDevice.orientation`, the QR sheet from
/// the interface again, each mapped case-for-case onto
/// `AVCaptureVideoOrientation`. Those tables say how a *phone* holds its
/// camera relative to its screen. On the iPhone Duo's inner display that
/// relation is a quarter turn different (the display a scene reports its
/// orientation against is not the one the camera's reference was laid out
/// for), so the inner screen's "portrait" put the preview 90° off: tilt the
/// phone up and the picture moved left.
///
/// The fix is to stop deriving it at all. `AVCaptureDevice.RotationCoordinator`
/// knows the camera's mounting and the display the preview layer is actually
/// on, so it is the single source of truth here:
///
/// - **preview angle** — what the preview layer's connection must be turned by
///   for the picture to be upright on *this* display, in this window, now;
/// - **capture angle** — what the output connections must be turned by for the
///   recorded frame to be horizon-level, from gravity (right under the system
///   rotation lock, like the system camera).
///
/// Who reads it — the audit, every orientation consumer in the app:
///
/// | consumer | reads |
/// |---|---|
/// | `CameraPreview` preview connection | preview angle (`applyPreview`) |
/// | `CaptureView` letterbox / grid / quad / shapes overlay pose | preview pose |
/// | Grid + Level overlay | preview angle, as the interface's turn in the camera's frame |
/// | movie output (every segment, burst segments included) | capture angle, run-locked |
/// | photo output (interval tick, scanner, DNG, single stills) | capture angle, run-locked |
/// | live-blend video data output | capture angle, run-locked |
/// | Scanner rectangle detector, Auto-shapes finder | capture pose |
/// | Watch / remote framing preview (`FramingPreviewService`) | capture pose |
/// | pairing QR scanner preview + viewport shape | its own tracker, same rules |
///
/// The run-locked rule is unchanged: a run takes the capture angle once at its
/// start and every segment/frame of that run reuses it, because a stitch gives
/// the whole clip one transform.
///
/// **macOS** still pins the preview and outputs to the sensor's own landscape
/// (`.landscapeRight`), as before. The coordinator would answer for a
/// Continuity Camera held upright, but the Mac's output paths, shape finder and
/// stills all assume the read-out pose today; moving the Mac over is its own
/// change and needs a Continuity Camera to verify against.
enum CaptureRotation {
    /// `degrees` snapped to the nearest quarter turn, in `[0, 360)`. Capture
    /// connections only take quarter turns, and every pose the app stores
    /// (`AVCaptureVideoOrientation`, `QuadOrientation`) is one.
    static func quarterTurn(_ degrees: CGFloat) -> CGFloat {
        guard degrees.isFinite else { return 0 }
        let snapped = ((degrees / 90).rounded() * 90).truncatingRemainder(dividingBy: 360)
        let wrapped = snapped < 0 ? snapped + 360 : snapped
        // -0 and 360 both mean "no turn".
        return wrapped == 360 ? 0 : wrapped + 0
    }

    /// The pose a connection turned by `degrees` writes — the fixed relation
    /// AVFoundation itself uses between `videoRotationAngle` and the
    /// deprecated `videoOrientation` (0 = the sensor's own landscape).
    static func pose(forAngle degrees: CGFloat) -> AVCaptureVideoOrientation {
        switch quarterTurn(degrees) {
        case 90: return .portrait
        case 180: return .landscapeLeft
        case 270: return .portraitUpsideDown
        default: return .landscapeRight
        }
    }

    /// The inverse of `pose(forAngle:)`.
    static func angle(for pose: AVCaptureVideoOrientation) -> CGFloat {
        switch pose {
        case .portrait: return 90
        case .landscapeLeft: return 180
        case .portraitUpsideDown: return 270
        case .landscapeRight: return 0
        @unknown default: return 90
        }
    }

    /// True when a picture turned by `degrees` stands with the sensor's long
    /// edge vertical — the letterbox is the sensor's aspect transposed.
    static func isUpright(_ degrees: CGFloat) -> Bool {
        let turn = quarterTurn(degrees)
        return turn == 90 || turn == 270
    }

    /// Turns `connection` to `degrees` when it can take that angle, skipping
    /// the write when it already holds it. Returns whether the connection now
    /// holds the angle.
    @discardableResult
    static func apply(_ degrees: CGFloat, to connection: AVCaptureConnection?) -> Bool {
        guard let connection else { return false }
        let target = quarterTurn(degrees)
        guard connection.isVideoRotationAngleSupported(target) else { return false }
        if connection.videoRotationAngle != target {
            connection.videoRotationAngle = target
        }
        return true
    }

    /// The angle a connection holds, as a whole number of degrees for logs —
    /// nil without one.
    static func describe(_ connection: AVCaptureConnection?) -> String {
        guard let connection else { return "none" }
        return "\(Int(connection.videoRotationAngle))°"
    }

    #if os(iOS)
    // MARK: Fallbacks — only while there is no camera device to coordinate

    /// The preview angle an interface orientation implies on an ordinary
    /// phone. Only the fallback for a moment with no capture device (the
    /// session still configuring, the Simulator); a coordinator replaces it
    /// as soon as there is one.
    static func fallbackPreviewAngle(interface: UIInterfaceOrientation) -> CGFloat {
        switch interface {
        case .landscapeLeft: return 180
        case .landscapeRight: return 0
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }
    #endif
}

/// The live preview + capture angles for one camera device and one preview
/// layer, kept current by an `AVCaptureDevice.RotationCoordinator`.
///
/// Main-thread only, like the preview layer it watches. Rebuilt whenever the
/// device or the layer changes — a lens hand-off, the DNG path's physical
/// constituent, the preview moving to another window or display (the Duo
/// folding or unfolding moves the scene between screens).
final class CaptureRotationTracker {
    struct Angles: Equatable {
        /// Degrees the preview connection turns by.
        var preview: CGFloat
        /// Degrees the output connections turn by for a horizon-level frame.
        var capture: CGFloat

        var previewPose: AVCaptureVideoOrientation { CaptureRotation.pose(forAngle: preview) }
        var capturePose: AVCaptureVideoOrientation { CaptureRotation.pose(forAngle: capture) }

        var logLine: String { "preview=\(Int(preview))° capture=\(Int(capture))°" }

        #if os(iOS)
        static let initial = Angles(preview: 90, capture: 90)
        #else
        static let initial = Angles(preview: 0, capture: 0)
        #endif
    }

    private(set) var angles: Angles = .initial
    /// True while a coordinator is answering; false on the fallback.
    private(set) var isCoordinated = false
    /// Called on the main thread whenever either angle changes.
    var onChange: ((Angles) -> Void)?

    private let label: String
    private weak var device: AVCaptureDevice?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observations: [NSKeyValueObservation] = []

    init(label: String) {
        self.label = label
    }

    deinit {
        observations.forEach { $0.invalidate() }
    }

    /// Point the tracker at a device and/or a layer. Pass the current value
    /// for whichever did not change.
    func attach(device: AVCaptureDevice?, previewLayer: AVCaptureVideoPreviewLayer?) {
        self.device = device
        self.previewLayer = previewLayer
        rebuild()
    }

    func attach(device: AVCaptureDevice?) {
        attach(device: device, previewLayer: previewLayer)
    }

    func attach(previewLayer: AVCaptureVideoPreviewLayer?) {
        attach(device: device, previewLayer: previewLayer)
    }

    /// The preview moved — to a window, to another display, across a fold.
    /// A coordinator is bound to the layer's display when it is made, so a
    /// new one is made rather than trusting the old one to notice.
    func previewLayerMoved() {
        rebuild()
    }

    /// Re-read the angles: on the fallback this is how a rotation is noticed;
    /// with a coordinator it is a cheap no-op confirmation.
    func refresh() {
        if let coordinator {
            read(coordinator)
        } else {
            publish(fallbackAngles(), coordinated: false)
        }
    }

    /// Turns the preview layer's connection to the current preview angle. The
    /// connection does not exist until the session has configured, so the
    /// preview calls this again on window attach and session start.
    func applyPreview() {
        CaptureRotation.apply(angles.preview, to: previewLayer?.connection)
    }

    private func rebuild() {
        observations.forEach { $0.invalidate() }
        observations = []
        coordinator = nil
        guard let device else {
            publish(fallbackAngles(), coordinated: false)
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        self.coordinator = coordinator
        // Delivered on whatever thread changed them; the angles are read back
        // on the main thread, where the layer lives.
        let onChange: (AVCaptureDevice.RotationCoordinator) -> Void = { [weak self] coordinator in
            if Thread.isMainThread {
                self?.read(coordinator)
            } else {
                DispatchQueue.main.async { self?.read(coordinator) }
            }
        }
        observations = [
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { coordinator, _ in
                onChange(coordinator)
            },
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { coordinator, _ in
                onChange(coordinator)
            },
        ]
        read(coordinator)
    }

    private func read(_ coordinator: AVCaptureDevice.RotationCoordinator) {
        // A stale callback from a coordinator this tracker has already
        // replaced must not overwrite the new one's answer.
        guard coordinator === self.coordinator else { return }
        publish(
            Angles(
                preview: CaptureRotation.quarterTurn(coordinator.videoRotationAngleForHorizonLevelPreview),
                capture: CaptureRotation.quarterTurn(coordinator.videoRotationAngleForHorizonLevelCapture)),
            coordinated: true)
    }

    private func publish(_ next: Angles, coordinated: Bool) {
        let changed = next != angles || coordinated != isCoordinated
        angles = next
        isCoordinated = coordinated
        applyPreview()
        guard changed else { return }
        LLog("rotation[\(label)]: \(next.logLine) source=\(coordinated ? "coordinator" : "fallback")"
            + " device=\(device?.localizedName ?? "none") layer=\(previewLayer == nil ? "none" : "set")")
        onChange?(next)
    }

    /// No device yet: what an ordinary phone would do, from the layer's own
    /// window scene when it has one. With no camera there is nothing to read
    /// gravity against the screen, so the screen is taken as upright and the
    /// capture angle follows the preview. A device-orientation guess is not
    /// safe here: on the Duo's inner screen the scene reports landscape while
    /// UIDevice still says portrait, which drew the Level a quarter turn off
    /// in the Simulator. The coordinator replaces both the moment a device
    /// attaches.
    private func fallbackAngles() -> Angles {
        #if os(iOS)
        let interface = previewLayer.flatMap { layer -> UIInterfaceOrientation? in
            sceneOrientation(of: layer)
        } ?? currentInterfaceOrientation()
        let preview = CaptureRotation.fallbackPreviewAngle(interface: interface)
        return Angles(preview: preview, capture: preview)
        #else
        return .initial
        #endif
    }

    #if os(iOS)
    private func sceneOrientation(of layer: CALayer) -> UIInterfaceOrientation? {
        var responder: UIResponder? = layer.delegate as? UIView
        while let current = responder {
            if let window = current as? UIWindow {
                return window.windowScene?.effectiveGeometry.interfaceOrientation
            }
            responder = current.next
        }
        return nil
    }
    #endif
}
