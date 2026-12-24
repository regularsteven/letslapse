#if os(iOS)
import AVFoundation
import Foundation
import Observation
import UIKit
import LetsLapseKit

/// Shape guide (#131) — the one object that knows what a guided shoot is
/// doing: the guide the person set (or the plan they walked), where the
/// tracker has the subject, whether the two agree, and when the next frame
/// goes.
///
/// It is the Scanner's `ScannerEngine` moved to the main actor and widened:
/// there, the scene alone decides when to fire, so the engine can live on the
/// camera's queue. Here the decision reads the tracker, the accelerometer and
/// the level, and feeds a countdown the screen draws — all main-actor things —
/// so this object decides and the camera only takes the frame it is asked for
/// (`CameraController.fireGuideFrame`).
///
/// `@Observable`, held in `@State` by the capture screen, for the reason the
/// live shape finder is: its readings change many times a second and should
/// re-render the views that draw them, not the capture screen's body.
@MainActor
@Observable
final class ShapeGuideSession {

    enum Phase: Equatable {
        case idle
        case running
        case paused
    }

    // MARK: What the person set

    /// Where the subject should sit and how big, with no plan. With a plan the
    /// target comes from the plan and this is the guide being set for the next
    /// waypoint.
    var guide: ShapeGuide?
    /// The plan the next shoot follows, if any.
    var plan: ShapeGuidePlan?
    /// The guide is being set: the viewfinder's own gestures are locked off
    /// and taps, drags and pinches belong to the guide.
    private(set) var isSettingGuide = false
    /// How the guide is being set.
    var tool: ShapeGuide.Kind = .subject
    /// Whether a drawn shape follows what is inside it. Off, the shape is an
    /// outline only: each new subject is framed into it by eye, nothing is
    /// tracked and nothing about framing is flagged — the "matching shapes
    /// across a set" use. A picked subject is always followed.
    var followsDrawnShape = true
    /// Whether the subject is held to the guide's size as well as its place.
    /// Off is an approach without a plan: the subject is meant to grow, so
    /// only its drift across the picture is compared and flagged. A plan
    /// always holds size — its growing target is what paces the approach.
    var holdsSize = true
    /// Ghost the frame just taken over the live view.
    var showsGhost = true
    /// Whether frames and waypoints record position and heading — the
    /// capture screen's geotag setting.
    @ObservationIgnored var recordsLocation = false

    // MARK: A plan being walked

    /// The plan being built, while one is.
    private(set) var draft: ShapeGuidePlan?
    var isPlanning: Bool { draft != nil }

    // MARK: Live readings

    /// The subject's bounds in the upright picture (top-left origin, 0…1), or
    /// nil when nothing is being followed.
    private(set) var tracked: CGRect?
    private(set) var confidence = 0.0
    /// A subject was being followed and has been lost. It stays lost until
    /// the person picks again — the guide never moves to something else.
    private(set) var trackingLost = false
    /// The session took the tracker's tap. False when it would not: tracking
    /// is unavailable and the screen says so.
    private(set) var trackerAttached = true
    /// Width ÷ height of the upright picture.
    private(set) var frameAspect: CGFloat = 3.0 / 4.0
    /// One line the viewfinder shows until the next thing replaces it.
    private(set) var notice: String?

    // MARK: A run

    private(set) var phase: Phase = .idle
    private(set) var countdown: ShapeGuideCadence.Countdown?
    /// Frames asked of the camera so far — the next frame's index.
    private(set) var frames = 0
    private(set) var flagged = 0
    /// Why the frame just taken was flagged; empty for a clean one.
    private(set) var lastFlags: ShapeGuideFlags = []
    /// Counts up at every frame, so the screen can flash on the change.
    private(set) var shotCount = 0
    /// The countdown's current length, once the pace is set.
    private(set) var interval: Double?
    /// The frame just taken, small and upright, for the ghost.
    private(set) var ghost: CGImage?
    /// Roughly where on the plan's route the phone is, when a fix is good
    /// enough to say.
    private(set) var route: ShapeGuidePlan.RouteProgress?
    private(set) var isSteady = false

    // MARK: Wiring

    @ObservationIgnored let tracker = ShapeGuideTracker()
    @ObservationIgnored private var cadence = ShapeGuideCadence()
    @ObservationIgnored private weak var camera: CameraController?
    @ObservationIgnored private weak var steadiness: SteadinessMonitor?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var awaitingCamera = false
    @ObservationIgnored private var armed = false
    @ObservationIgnored private var pose: AVCaptureVideoOrientation = .portrait
    @ObservationIgnored private var levelDegrees: Double?
    @ObservationIgnored private var lastRouteAt = Date.distantPast
    @ObservationIgnored private let haptic = UIImpactFeedbackGenerator(style: .rigid)

    /// The pose the tracker's readings are upright in.
    private(set) var orientation: QuadOrientation = .right

    // MARK: Tuning

    /// The tolerances a frame is judged against. Starting values; a field
    /// test moves them with `-shapeguide.positionTolerance 0.05
    /// -shapeguide.sizeTolerance 0.15 -shapeguide.levelTolerance 3` on a
    /// DEBUG-hooks build, the way the Scanner's thresholds are moved.
    @ObservationIgnored let tolerance: ShapeGuideTolerance = {
        var tolerance = ShapeGuideTolerance.standard
        #if DEBUG
        let defaults = UserDefaults.standard
        if let value = positive(defaults, "shapeguide.positionTolerance") { tolerance.position = value }
        if let value = positive(defaults, "shapeguide.sizeTolerance") { tolerance.size = value }
        if let value = positive(defaults, "shapeguide.levelTolerance") { tolerance.levelDegrees = value }
        #endif
        return tolerance
    }()

    /// The countdown's settings: `-shapeguide.readyHold 0.6
    /// -shapeguide.maxChange 0.15 -shapeguide.paceShots 3` on a DEBUG-hooks
    /// build.
    @ObservationIgnored private let cadenceSettings: ShapeGuideCadence.Settings = {
        var settings = ShapeGuideCadence.Settings.standard
        #if DEBUG
        let defaults = UserDefaults.standard
        if let value = positive(defaults, "shapeguide.readyHold") { settings.readyHold = value }
        if let value = positive(defaults, "shapeguide.maxChange") { settings.maxChangePerShot = value }
        if let value = positive(defaults, "shapeguide.paceShots") { settings.paceShots = max(2, Int(value)) }
        #endif
        return settings
    }()

    #if DEBUG
    private static func positive(_ defaults: UserDefaults, _ key: String) -> Double? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.double(forKey: key)
        return value > 0 ? value : nil
    }
    #endif

    // MARK: - What the screen reads

    /// The plan the run in hand follows: the chosen one, if it can be shot.
    var activePlan: ShapeGuidePlan? {
        guard !isPlanning, let plan, plan.isShootable else { return nil }
        return plan
    }

    /// Where the subject should be for the next frame.
    var target: ShapeGuide? {
        if let activePlan { return activePlan.target(atFrame: frames) }
        return guide
    }

    /// Whether the guide in hand is compared against a followed subject.
    var follows: Bool {
        guard let target else { return false }
        return target.kind == .subject || activePlan != nil || followsDrawnShape
    }

    /// The gap between where the subject is and where it should be, when
    /// both are known.
    var alignment: ShapeGuideAlignment? {
        guard follows, let target, let tracked else { return nil }
        return ShapeGuideAlignment(
            measured: ShapeGuide(kind: target.kind, rect: tracked), target: target, tolerance: tolerance,
            comparesSize: comparesSize)
    }

    /// Whether size counts: always with a plan, else the person's choice.
    var comparesSize: Bool { activePlan != nil || holdsSize }

    /// The target as the viewfinder draws it. Held to place only, it is drawn
    /// at the subject's own size — an outline at the size the guide was set
    /// at, beside a subject five times bigger, would read as a fault that is
    /// not one.
    var drawnTarget: ShapeGuide? {
        guard let target else { return nil }
        guard !comparesSize, follows, let tracked else { return target }
        return ShapeGuide(kind: target.kind, centerX: target.centerX, centerY: target.centerY,
                          width: Double(tracked.width), height: Double(tracked.height))
    }

    /// The guide in hand is a drawn shape that follows what is inside it —
    /// as opposed to a picked subject, or a plan's guides.
    var followsDrawnOutline: Bool {
        guard activePlan == nil, let guide else { return false }
        return guide.kind != .subject && followsDrawnShape
    }

    var isAligned: Bool { alignment?.isAligned ?? false }
    var nudge: ShapeGuideAlignment.Nudge? { alignment?.nudges(tolerance: tolerance).first }
    var planPosition: ShapeGuidePlan.Position? { activePlan?.position(atFrame: frames) }
    /// A shoot can start once there is something to aim at.
    var canStart: Bool { target != nil }
    /// The subject needs picking (again) before anything can be compared.
    var needsSubject: Bool { follows && tracked == nil }

    // MARK: - Arming

    /// The mode is armed: take the tracker's tap and wake the sensors.
    func arm(camera: CameraController, steadiness: SteadinessMonitor) {
        self.camera = camera
        self.steadiness = steadiness
        guard !armed else {
            wakeSensors()
            return
        }
        armed = true
        tracker.onSample = { [weak self] sample in
            Task { @MainActor in self?.ingest(sample) }
        }
        tracker.onPick = { [weak self] outcome in
            Task { @MainActor in self?.answer(outcome) }
        }
        setPose(camera.currentCaptureOrientation)
        camera.startGuideTap(tracker) { [weak self] attached in
            guard let self else { return }
            self.trackerAttached = attached
            if !attached { self.notice = "Tracking isn't available right now" }
        }
        wakeSensors()
        LLog("guide: armed")
    }

    /// The mode is no longer armed. A run in flight is left alone — it ends
    /// through the shutter, and `runEnded` tidies up after it.
    func disarm() {
        guard armed, phase == .idle else { return }
        armed = false
        camera?.stopGuideTap()
        tracker.clear()
        tracker.onSample = nil
        tracker.onPick = nil
        LocationService.shared.stopHeadingUpdates()
        isSettingGuide = false
        draft = nil
        tracked = nil
        trackingLost = false
        notice = nil
        ghost = nil
        LLog("guide: disarmed")
    }

    private func wakeSensors() {
        steadiness?.start()
        if recordsLocation { LocationService.shared.startHeadingUpdates() }
    }

    /// The pose a still captured now would be tagged with. A turn of the
    /// phone changes what "upright" is, so a guide set in the old pose would
    /// sit a quarter turn off: it is dropped, and the screen says why.
    func setPose(_ pose: AVCaptureVideoOrientation) {
        guard phase == .idle else { return }
        let quad = QuadOrientation(pose: pose)
        let image: CGImagePropertyOrientation
        switch quad {
        case .up: image = .up
        case .right: image = .right
        case .down: image = .down
        case .left: image = .left
        }
        tracker.setOrientation(image)
        self.pose = pose
        guard quad != orientation else { return }
        orientation = quad
        if guide != nil || tracked != nil {
            tracker.clear()
            tracked = nil
            trackingLost = false
            if !isPlanning, activePlan == nil { guide = nil }
            notice = "Turned — set the guide again"
        }
    }

    // MARK: - Setting the guide

    func beginSettingGuide() {
        guard phase == .idle else { return }
        isSettingGuide = true
        notice = nil
    }

    func finishSettingGuide() {
        isSettingGuide = false
        if notice?.hasPrefix("Nothing") == true { notice = nil }
    }

    /// A tap on the picture, at an upright point (top-left origin, 0…1).
    /// Returns whether the guide took it; if not, the tap is the viewfinder's
    /// (a focus tap).
    func handleTap(at point: CGPoint) -> Bool {
        guard trackerAttached else { return isSettingGuide }
        if isSettingGuide {
            guard tool == .subject || activePlan != nil else { return true }
            notice = nil
            tracker.pick(at: point)
            return true
        }
        // Outside the guide state a tap is the guide's only when the subject
        // has been lost: tapping it is how it is found again, mid-run too.
        if trackingLost || (phase != .idle && needsSubject) {
            notice = nil
            if followsDrawnOutline, let guide {
                // A drawn shape has no subject to lift: the person frames the
                // thing back inside the shape and taps, and the tracker starts
                // again on what is inside it now.
                tracker.follow(guide.rect, isSubject: false)
            } else {
                tracker.pick(at: point)
            }
            return true
        }
        return false
    }

    private func answer(_ outcome: ShapeGuideTracker.PickOutcome) {
        switch outcome {
        case .picked(let subject, let coverage):
            // The picked subject becomes the target only while a guide is
            // being set. Finding a lost subject again mid-run must not move
            // the target it was being held to.
            if isSettingGuide || isPlanning, activePlan == nil {
                guide = subject
            }
            notice = coverage < 0.35 ? "Picked — it's see-through, so a drawn shape may hold better" : nil
        case .nothingThere:
            notice = "Nothing to pick there — try again, or draw a shape"
        case .failed:
            notice = "Couldn't pick a subject — draw a shape instead"
        }
    }

    /// A shape the person drew, in the upright picture. `finished` is the end
    /// of the drag: that is when the tracker starts on what is inside it.
    func draw(_ rect: CGRect, finished: Bool) {
        guard isSettingGuide, tool != .subject else { return }
        let drawn = ShapeGuide(kind: tool, rect: rect.standardized).clamped()
        guide = drawn
        if finished { followDrawnShape() }
    }

    /// The guide moved by a fraction of the frame.
    func moveGuide(byX dx: Double, y dy: Double, finished: Bool) {
        guard isSettingGuide, let current = guide else { return }
        guide = current.moved(byX: dx, y: dy)
        if finished, current.kind != .subject { followDrawnShape() }
    }

    /// The pinch, while the guide is being set: it resizes the guide, never
    /// the lens.
    func scaleGuide(by factor: Double, finished: Bool) {
        guard isSettingGuide, let current = guide else { return }
        guide = current.scaled(by: factor)
        if finished, current.kind != .subject { followDrawnShape() }
    }

    /// Starts (or stops) following what is inside a drawn shape.
    func followDrawnShape() {
        guard let guide, guide.kind != .subject else { return }
        if followsDrawnShape {
            tracker.follow(guide.rect, isSubject: false)
        } else {
            tracker.clear()
        }
    }

    /// Puts the target where the subject is right now — the quick way to set
    /// the next waypoint's guide after walking to it.
    func matchSubject() {
        guard let tracked, let current = guide ?? target else { return }
        guide = ShapeGuide(kind: current.kind, rect: tracked).clamped()
    }

    func clearGuide() {
        guard phase == .idle else { return }
        guide = nil
        tracker.clear()
        tracked = nil
        trackingLost = false
        notice = nil
    }

    // MARK: - Planning a shoot

    /// Starts walking a new plan: the guide state stays open, and each
    /// waypoint is added from where the person stands.
    func beginPlanning(named name: String) {
        guard phase == .idle else { return }
        draft = ShapeGuidePlan(name: name)
        isSettingGuide = true
        notice = nil
    }

    /// Adds a waypoint from here: the picture, where and which way, and the
    /// guide as it is set now.
    func addWaypoint() {
        guard draft != nil, let guide else {
            notice = "Set the guide first — tap the subject or draw a shape"
            return
        }
        let location = recordsLocation ? LocationService.shared.latestFix : nil
        let heading = recordsLocation ? LocationService.shared.latestHeading : nil
        tracker.snapshot { [weak self] image in
            let jpeg = image.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.72) }
            Task { @MainActor in
                guard let self, self.draft != nil else { return }
                self.draft?.waypoints.append(ShapeGuidePlan.Waypoint(
                    guide: guide, thumbnail: jpeg, location: location, heading: heading))
                let count = self.draft?.waypoints.count ?? 0
                self.notice = "Waypoint \(count) saved"
                LLog("guide plan: waypoint \(count) — guide \(String(format: "%.0f%% × %.0f%%", guide.width * 100, guide.height * 100))"
                     + " location \(location.map { String(format: "±%.0f m", $0.horizontalAccuracy) } ?? "none")"
                     + " heading \(heading.map { String(format: "%.0f° ±%.0f°", $0.degrees, $0.accuracy) } ?? "none")")
            }
        }
    }

    func removeLastWaypoint() {
        guard draft?.waypoints.isEmpty == false else { return }
        draft?.waypoints.removeLast()
        notice = nil
    }

    /// Ends the walk. Returns the plan when there is one to shoot — it needs
    /// a start and somewhere to go — having shared the default frame count
    /// between its legs by how much the subject changes on each.
    func finishPlanning() -> ShapeGuidePlan? {
        defer {
            draft = nil
            isSettingGuide = false
            notice = nil
        }
        guard var plan = draft, plan.isShootable else { return nil }
        plan.spreadFrames(total: (plan.waypoints.count - 1) * ShapeGuidePlan.defaultFramesPerLeg + 1)
        return plan
    }

    func cancelPlanning() {
        draft = nil
        isSettingGuide = false
        notice = nil
    }

    // MARK: - A run

    /// Starts the shoot. `preferRAW` is the format dial's answer.
    func start(preferRAW: Bool) {
        guard phase == .idle, !awaitingCamera, let camera, target != nil else { return }
        isSettingGuide = false
        frames = 0
        flagged = 0
        lastFlags = []
        ghost = nil
        route = nil
        interval = nil
        notice = nil
        awaitingCamera = true
        wakeSensors()
        camera.startGuideRun(preferRAW: preferRAW, plan: activePlan) { [weak self] started in
            guard let self else { return }
            self.awaitingCamera = false
            guard started else {
                self.notice = "Couldn't start the shoot"
                return
            }
            self.cadence = ShapeGuideCadence(settings: self.cadenceSettings)
            self.cadence.start(at: Date())
            self.phase = .running
            self.countdown = self.cadence.countdown(at: Date())
            self.haptic.prepare()
            self.startTimer()
        }
    }

    func togglePause() {
        let now = Date()
        switch phase {
        case .running:
            cadence.pause(at: now)
            phase = .paused
            countdown = .paused
            LLog("guide: paused at frame \(frames)")
        case .paused:
            cadence.resume(at: now)
            phase = .running
            countdown = cadence.countdown(at: now)
            LLog("guide: resumed")
        case .idle:
            break
        }
    }

    /// The camera's run flag went down — the shutter, a stop from the Watch,
    /// the screen closing. Whatever ended it, the session stands down here.
    func runEnded() {
        timer?.invalidate()
        timer = nil
        guard phase != .idle else { return }
        cadence.stop()
        phase = .idle
        countdown = nil
        awaitingCamera = false
        LLog("guide: run ended — \(frames) frames, \(flagged) flagged")
        // The finish path stops the motion monitor for every shoot; the mode
        // is still armed, so its readings are still needed.
        if armed { wakeSensors() }
    }

    private func startTimer() {
        timer?.invalidate()
        // Ten times a second: enough for a countdown that reads smoothly and
        // a shutter that lands within a tenth of the beat.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard phase == .running else { return }
        let now = Date()
        let steady = steadiness?.isStill ?? true
        if steady != isSteady { isSteady = steady }
        // Read every tick, not only at the shutter: the level sensor switches
        // itself off after six seconds without a read.
        levelDegrees = LevelSensor.shared.rollDegrees
        updateRoute(at: now)

        let ready = steady && (follows ? isAligned : true)
        let due = cadence.tick(ready: ready, at: now)
        let next = cadence.countdown(at: now)
        if next != countdown { countdown = next }
        if due, !awaitingCamera { fire(at: now, steady: steady) }
    }

    private func fire(at now: Date, steady: Bool) {
        guard let camera, let target else { return }
        let follows = self.follows
        let alignment = self.alignment
        let flags = ShapeGuideFlags.evaluate(
            alignment: alignment, steady: steady, levelDegrees: levelDegrees,
            tolerance: tolerance, follows: follows)
        // Ready, for the pace's purposes, is what the countdown was told: the
        // level is a guide and never held a frame back.
        let ready = flags.isDisjoint(with: [.position, .size, .steadiness, .trackingLost])
        let shot = cadence.fired(at: now, ready: ready)
        let position = planPosition
        let entry = ShapeGuideLog.Entry(
            frame: frames, captureTime: now, target: target,
            measured: follows ? tracked.map { ShapeGuide(kind: target.kind, rect: $0) } : nil,
            confidence: follows && tracked != nil ? confidence : nil,
            flags: flags,
            offsetX: alignment?.offsetX, offsetY: alignment?.offsetY, sizeRatio: alignment?.sizeRatio,
            motion: steadiness?.magnitude, levelDegrees: levelDegrees,
            interval: shot.interval, pace: shot.pace, gap: shot.gap,
            pausedBefore: shot.pausedBefore > 0 ? shot.pausedBefore : nil,
            settingPace: shot.settingPace ? true : nil,
            leg: position?.leg, legFraction: position?.fraction,
            location: recordsLocation ? LocationService.shared.latestFix : nil,
            heading: recordsLocation ? LocationService.shared.latestHeading : nil)

        awaitingCamera = true
        camera.fireGuideFrame(CameraController.GuideFrame(entry: entry)) { [weak self] sent in
            guard let self else { return }
            self.awaitingCamera = false
            guard sent else {
                LLog("guide: a beat was missed — the camera was still writing the frame before")
                return
            }
            self.frames += 1
            self.shotCount += 1
            self.lastFlags = flags
            if !flags.isEmpty { self.flagged += 1 }
            self.interval = self.cadence.interval
            self.haptic.impactOccurred()
            self.haptic.prepare()
            if self.showsGhost {
                self.tracker.snapshot { [weak self] image in
                    Task { @MainActor in self?.ghost = image }
                }
            }
            if !flags.isEmpty {
                LLog("guide: frame \(self.frames) flagged — \(flags.reasons.joined(separator: ", "))")
            }
        }
    }

    private func updateRoute(at now: Date) {
        guard recordsLocation, let plan = activePlan, now.timeIntervalSince(lastRouteAt) >= 1 else { return }
        lastRouteAt = now
        let progress = LocationService.shared.latestFix.flatMap { plan.routeProgress(for: $0) }
        if progress != route { route = progress }
    }

    // MARK: - Tracker readings

    private func ingest(_ sample: ShapeGuideTracker.Sample) {
        if sample.frameAspect != frameAspect { frameAspect = sample.frameAspect }
        if sample.lost != trackingLost { trackingLost = sample.lost }
        if sample.rect != tracked { tracked = sample.rect }
        if sample.confidence != confidence { confidence = sample.confidence }
        if phase == .idle {
            let steady = steadiness?.isStill ?? true
            if steady != isSteady { isSteady = steady }
        }
    }

    // MARK: - Staging (DEBUG)

    #if DEBUG
    /// `LL_SHAPEGUIDE=<state>` freezes a state for a screenshot. The simulator
    /// has no camera, so no tracker ever reports and no run ever starts: every
    /// one of these screens is unreachable off-device without it.
    func stage(_ state: String) {
        let target = ShapeGuide(kind: .subject, centerX: 0.46, centerY: 0.44, width: 0.22, height: 0.34)
        trackerAttached = true
        switch state {
        case "setting":
            guide = target
            tracked = target.rect
            isSettingGuide = true
        case "drawing":
            tool = .ellipse
            guide = ShapeGuide(kind: .ellipse, centerX: 0.5, centerY: 0.42, width: 0.36, height: 0.27)
            tracked = guide?.rect
            isSettingGuide = true
        case "planning":
            draft = Self.stagedPlan(waypoints: 2)
            guide = target
            tracked = target.rect
            isSettingGuide = true
            notice = "Waypoint 2 saved"
        case "aligned":
            guide = target
            tracked = target.rect.offsetBy(dx: 0.008, dy: -0.006)
            isSteady = true
        case "pace":
            guide = target
            tracked = target.rect.offsetBy(dx: 0.01, dy: 0.004)
            phase = .running
            frames = 2
            shotCount = 2
            isSteady = true
            countdown = .settingPace(shot: 3, of: 4, hold: 0.6)
        case "running":
            guide = target
            tracked = target.rect.offsetBy(dx: 0.085, dy: 0.02)
            phase = .running
            frames = 17
            flagged = 2
            shotCount = 17
            interval = 5.4
            countdown = .beat(remaining: 2.3, interval: 5.4)
        case "plan":
            plan = Self.stagedPlan(waypoints: 4)
            tracked = plan?.target(atFrame: 19)?.rect.offsetBy(dx: -0.03, dy: 0.01)
            phase = .running
            frames = 19
            flagged = 1
            shotCount = 19
            interval = 6.1
            isSteady = true
            countdown = .beat(remaining: 4.0, interval: 6.1)
        case "paused":
            guide = target
            tracked = target.rect
            phase = .paused
            frames = 23
            flagged = 3
            interval = 5.4
            countdown = .paused
        case "lost":
            guide = target
            tracked = nil
            trackingLost = true
            phase = .running
            frames = 9
            flagged = 1
            shotCount = 9
            interval = 5.0
            lastFlags = [.trackingLost]
            countdown = .beat(remaining: 3.1, interval: 5.0)
        default:
            // Armed, guide set, the subject a little off it.
            guide = target
            tracked = target.rect.offsetBy(dx: 0.06, dy: 0.015)
        }
    }

    static func stagedPlan(waypoints count: Int) -> ShapeGuidePlan {
        let guides: [ShapeGuide] = [
            ShapeGuide(kind: .subject, centerX: 0.34, centerY: 0.52, width: 0.09, height: 0.13),
            ShapeGuide(kind: .subject, centerX: 0.46, centerY: 0.50, width: 0.14, height: 0.21),
            ShapeGuide(kind: .subject, centerX: 0.50, centerY: 0.46, width: 0.38, height: 0.62),
            ShapeGuide(kind: .subject, centerX: 0.55, centerY: 0.50, width: 0.16, height: 0.24),
        ]
        var plan = ShapeGuidePlan(name: "La Puntilla", waypoints: guides.prefix(count).enumerated().map { index, guide in
            ShapeGuidePlan.Waypoint(
                guide: guide,
                location: GeoFix(latitude: 28.1496 + Double(index) * 0.0003, longitude: -15.4334,
                                 horizontalAccuracy: 5, timestamp: Date()),
                heading: HeadingFix(magnetic: 40 + Double(index) * 25, accuracy: 10, timestamp: Date()))
        })
        if plan.isShootable { plan.spreadFrames(total: 45) }
        return plan
    }
    #endif
}
#endif
