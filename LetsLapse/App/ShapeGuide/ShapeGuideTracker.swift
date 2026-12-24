#if os(iOS)
import Foundation
import AVFoundation
import CoreImage
import CoreVideo
import ImageIO
import Vision
import LetsLapseKit

// Shape guide (#131) — where the subject actually is.
//
// The plan (or the guide the person set) says where the subject *should* sit;
// this says where it *does*, from the same preview frames the viewfinder
// shows. Two Vision passes share the tap:
//
// - **The pick** — "tap the subject": the system's subject lift
//   (`SubjectLift`, in the Kit) finds the thing under the finger and its
//   bounds. One frame, on demand.
// - **The track** — `VNTrackObjectRequest`, every sampled frame, following
//   those bounds as the person walks.
//
// A third, slow pass keeps the two honest with each other: every couple of
// seconds a picked subject is lifted again and, **only if the lift finds the
// same thing where the tracker has it**, the tracker is tightened onto it. A
// tracker's box drifts in size as a subject grows, and size is the measure of
// distance this whole mode leans on.
//
// The rule the brief sets and everything here keeps: **never jump silently to
// another object.** A subject that is lost is reported lost and stays lost
// until the person picks again.

/// Receives the preview frames the camera taps off the session for the Shape
/// guide and runs the pick and the track on them, synchronously on its own
/// queue — for the reason the Scanner's detector does: a `CVPixelBuffer` is
/// only guaranteed for the life of its sample buffer.
final class ShapeGuideTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    /// One reading of where the subject is.
    struct Sample: Sendable {
        /// The subject's bounds in the upright picture, top-left origin, each
        /// axis 0…1. Nil when nothing is being followed.
        var rect: CGRect?
        /// The tracker's own confidence in `rect`, 0…1.
        var confidence: Double
        /// A subject was being followed and has been lost. Stays true until
        /// the person picks again.
        var lost: Bool
        var time: Date
        /// Width ÷ height of the upright frames the tap is delivering.
        var frameAspect: CGFloat
    }

    enum PickOutcome: Sendable {
        case picked(ShapeGuide, coverage: Double)
        /// The tap landed on plain background.
        case nothingThere
        case failed(String)
    }

    /// `.default`: the same seat the Photo viewfinder's shape pass settled on
    /// — below the interface, and off the efficiency cores.
    let queue = DispatchQueue(label: "letslapse.shapeguide.tracker", qos: .default)

    /// Called on `queue` with each reading.
    var onSample: ((Sample) -> Void)?
    /// Called on `queue` when a pick has been answered.
    var onPick: ((PickOutcome) -> Void)?

    // MARK: Tuning

    /// Ceiling on the tracking rate. A guide that redraws fifteen times a
    /// second follows a turning hand; more is heat for nothing.
    static let minimumInterval: TimeInterval = 1.0 / 15
    /// After a sample of `d` seconds the queue rests at least this many `d`,
    /// so the pass never holds a core however slow a frame was — the governor
    /// the shape pass needed (2026-09-11, an 8 fps viewfinder).
    static let restFactor = 1.0
    /// Below this the tracker is guessing.
    static let confidenceFloor: Float = 0.3
    /// How long the tracker may guess before the subject is called lost.
    static let lostAfter: TimeInterval = 0.8
    /// How often a picked subject is lifted again to tighten the box.
    static let refreshInterval: TimeInterval = 2.0

    // MARK: Requests (any thread, behind the lock)

    private let lock = NSLock()
    private var imageOrientation: CGImagePropertyOrientation = .right
    private var pendingPick: CGPoint?
    private var pendingSeed: (rect: CGRect, isSubject: Bool)?
    private var pendingClear = false
    private var pendingSnapshots: [(CGImage?) -> Void] = []

    /// The turn that makes a preview buffer upright — the pose a still
    /// captured now would be tagged with. Pushed by the capture screen.
    func setOrientation(_ orientation: CGImagePropertyOrientation) {
        lock.withLock { imageOrientation = orientation }
    }

    /// "Tap the subject": lift whatever is at `point` (upright, top-left
    /// origin, 0…1) out of the next frame and follow it.
    func pick(at point: CGPoint) {
        lock.withLock {
            pendingPick = point
            pendingSeed = nil
            pendingClear = false
        }
    }

    /// Follow what is inside `rect` — a shape the person drew over the
    /// subject, or a subject's bounds from elsewhere.
    func follow(_ rect: CGRect, isSubject: Bool) {
        lock.withLock {
            pendingSeed = (rect, isSubject)
            pendingPick = nil
            pendingClear = false
        }
    }

    /// Stop following. Also forgets a loss.
    func clear() {
        lock.withLock {
            pendingClear = true
            pendingPick = nil
            pendingSeed = nil
        }
    }

    /// The next frame, upright and small (≤ 720 px), on `queue` — the ghost
    /// of the frame just taken, and a waypoint's picture.
    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        lock.withLock { pendingSnapshots.append(completion) }
    }

    // MARK: State (queue-confined)

    private var sequenceHandler = VNSequenceRequestHandler()
    private var trackRequest: VNTrackObjectRequest?
    private var followingSubject = false
    private var isLost = false
    private var lowConfidenceSince: Date?
    private var lastRefreshAt = Date.distantPast
    private var refreshInterval = ShapeGuideTracker.refreshInterval
    private var nextAllowed = Date.distantPast
    private var lastLogAt = Date.distantPast
    private lazy var imageContext = CIContext(options: [.cacheIntermediates: false])

    #if DEBUG
    /// `-shapeguide.refresh 0` switches the periodic re-lift off, to see what
    /// the tracker does on its own; any other value is its interval in seconds.
    private static let refreshOverride: TimeInterval? = {
        guard UserDefaults.standard.object(forKey: "shapeguide.refresh") != nil else { return nil }
        return UserDefaults.standard.double(forKey: "shapeguide.refresh")
    }()
    #endif

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard now >= nextAllowed, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let (orientation, pick, seed, clear, snapshots): (
            CGImagePropertyOrientation, CGPoint?, (rect: CGRect, isSubject: Bool)?, Bool, [(CGImage?) -> Void]
        ) = lock.withLock {
            defer {
                pendingPick = nil
                pendingSeed = nil
                pendingClear = false
                pendingSnapshots = []
            }
            return (imageOrientation, pendingPick, pendingSeed, pendingClear, pendingSnapshots)
        }

        if !snapshots.isEmpty {
            let image = uprightImage(buffer, orientation: orientation, longEdge: 720)
            for completion in snapshots { completion(image) }
        }
        if clear {
            endTracking()
            isLost = false
        }
        if let pick {
            answerPick(at: pick, in: buffer, orientation: orientation, now: now)
        } else if let seed {
            beginTracking(seed.rect, isSubject: seed.isSubject, now: now)
        }

        let aspect = Self.uprightAspect(of: buffer, orientation: orientation)
        if trackRequest != nil {
            track(buffer, orientation: orientation, aspect: aspect, now: now)
        } else {
            onSample?(Sample(rect: nil, confidence: 0, lost: isLost, time: now, frameAspect: aspect))
        }

        let took = Date().timeIntervalSince(now)
        nextAllowed = Date().addingTimeInterval(max(Self.minimumInterval - took, Self.restFactor * took))
    }

    // MARK: The pick

    private func answerPick(
        at point: CGPoint, in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, now: Date
    ) {
        do {
            let lift = try SubjectLift(pixelBuffer: buffer, orientation: orientation)
            guard let subject = lift.subject(at: point) else {
                LLog(String(format: "guide: pick at %.2f, %.2f found nothing (%d subject(s) in view, %.0f ms)",
                            point.x, point.y, lift.subjects.count, lift.seconds * 1000))
                onPick?(.nothingThere)
                return
            }
            LLog(String(format: "guide: picked a subject %.0f%% × %.0f%% of the frame, fills %.0f%% of its bounds (%.0f ms)",
                        subject.rect.width * 100, subject.rect.height * 100, subject.coverage * 100, lift.seconds * 1000))
            beginTracking(subject.rect, isSubject: true, now: now)
            onPick?(.picked(subject.guide, coverage: subject.coverage))
        } catch {
            LLog("guide: subject lift failed — \(error.localizedDescription)")
            onPick?(.failed(error.localizedDescription))
        }
    }

    // MARK: The track

    private func beginTracking(_ rect: CGRect, isSubject: Bool, now: Date) {
        // A fresh handler per subject: Vision keeps a tracker alive inside the
        // handler until it is told a frame is the last, and there is a small
        // fixed number of them. Dropping the handler drops its trackers.
        sequenceHandler = VNSequenceRequestHandler()
        let observation = VNDetectedObjectObservation(boundingBox: Self.visionRect(rect))
        let request = VNTrackObjectRequest(detectedObjectObservation: observation)
        request.trackingLevel = .accurate
        trackRequest = request
        followingSubject = isSubject
        isLost = false
        lowConfidenceSince = nil
        lastRefreshAt = now
        refreshInterval = Self.refreshInterval
    }

    private func endTracking() {
        trackRequest = nil
        sequenceHandler = VNSequenceRequestHandler()
        lowConfidenceSince = nil
    }

    private func track(
        _ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, aspect: CGFloat, now: Date
    ) {
        guard let request = trackRequest else { return }
        var observation: VNDetectedObjectObservation?
        do {
            try sequenceHandler.perform([request], on: buffer, orientation: orientation)
            observation = request.results?.first as? VNDetectedObjectObservation
        } catch {
            LLog("guide: tracker failed — \(error.localizedDescription)")
        }
        guard let observation else {
            lose(reason: "the tracker returned nothing", aspect: aspect, now: now)
            return
        }
        request.inputObservation = observation
        var rect = Self.uprightRect(observation.boundingBox)

        // A box that has slid off the picture or collapsed is not a subject.
        let inFrame = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let visible = inFrame.isNull ? 0 : (inFrame.width * inFrame.height) / max(rect.width * rect.height, 1e-9)
        let plausible = rect.width > 0.01 && rect.height > 0.01 && visible > 0.5

        if observation.confidence < Self.confidenceFloor || !plausible {
            let since = lowConfidenceSince ?? now
            lowConfidenceSince = since
            if now.timeIntervalSince(since) >= Self.lostAfter {
                lose(reason: plausible
                        ? String(format: "confidence %.2f for %.1f s", observation.confidence, Self.lostAfter)
                        : "its box left the frame",
                     aspect: aspect, now: now)
                return
            }
        } else {
            lowConfidenceSince = nil
            if let tightened = refresh(rect, in: buffer, orientation: orientation, now: now) {
                rect = tightened
            }
        }

        if now.timeIntervalSince(lastLogAt) >= 5 {
            lastLogAt = now
            LLog(String(format: "guide: tracking — centre %.0f%%, %.0f%% · %.0f%% × %.0f%% · confidence %.2f",
                        rect.midX * 100, rect.midY * 100, rect.width * 100, rect.height * 100,
                        observation.confidence))
        }
        onSample?(Sample(
            rect: rect, confidence: Double(observation.confidence), lost: false, time: now, frameAspect: aspect))
    }

    /// Lifts a picked subject again, now and then, and tightens the tracker
    /// onto it — but only when the lift finds the same thing in the same
    /// place. Returns the tightened bounds, or nil when nothing changed.
    private func refresh(
        _ rect: CGRect, in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, now: Date
    ) -> CGRect? {
        guard followingSubject else { return nil }
        var interval = refreshInterval
        #if DEBUG
        if let override = Self.refreshOverride {
            if override <= 0 { return nil }
            interval = override
        }
        #endif
        guard now.timeIntervalSince(lastRefreshAt) >= interval else { return nil }
        lastRefreshAt = now
        guard let lift = try? SubjectLift(pixelBuffer: buffer, orientation: orientation) else { return nil }
        // A lift this slow is costing the viewfinder frames: ask less often.
        if lift.seconds > 0.35 {
            refreshInterval = min(refreshInterval * 2, 8)
            LLog(String(format: "guide: subject lift took %.0f ms — refreshing every %.0f s", lift.seconds * 1000, refreshInterval))
        }
        guard let subject = lift.subject(matching: rect) else { return nil }
        // Tighten: start the tracker again on the subject's own bounds. Same
        // subject by the overlap test, so this is never a jump.
        sequenceHandler = VNSequenceRequestHandler()
        let request = VNTrackObjectRequest(
            detectedObjectObservation: VNDetectedObjectObservation(boundingBox: Self.visionRect(subject.rect)))
        request.trackingLevel = .accurate
        trackRequest = request
        return subject.rect
    }

    private func lose(reason: String, aspect: CGFloat, now: Date) {
        LLog("guide: lost the subject — \(reason)")
        endTracking()
        isLost = true
        onSample?(Sample(rect: nil, confidence: 0, lost: true, time: now, frameAspect: aspect))
    }

    // MARK: Geometry

    /// Upright top-left bounds as Vision's bottom-left ones.
    private static func visionRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func uprightRect(_ vision: CGRect) -> CGRect {
        CGRect(x: vision.minX, y: 1 - vision.maxY, width: vision.width, height: vision.height)
    }

    private static func uprightAspect(of buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CGFloat {
        let width = CGFloat(CVPixelBufferGetWidth(buffer)), height = CGFloat(CVPixelBufferGetHeight(buffer))
        guard width > 0, height > 0 else { return 3.0 / 4.0 }
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored: return height / width
        default: return width / height
        }
    }

    private func uprightImage(
        _ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, longEdge: CGFloat
    ) -> CGImage? {
        var image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        let scale = min(1, longEdge / max(image.extent.width, image.extent.height))
        if scale < 1 { image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        return imageContext.createCGImage(image, from: image.extent.integral)
    }
}
#endif
