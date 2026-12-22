import Foundation

/// **When the shutter goes** in a Shape guide shoot — a countdown that follows
/// the person instead of a timer they have to keep up with.
///
/// The shoot it exists for is a walk: step, settle, click, step, settle,
/// click. Nobody walks to a metronome, so the cadence is the person's:
///
/// 1. **The first few shots set the pace.** While `settingPace`, a frame is
///    taken when the person has moved, come back onto the guide and held
///    there for `readyHold`. The gaps between those frames are the baseline.
/// 2. **Then the countdown runs, and follows.** While `following`, a frame is
///    taken when the countdown reaches zero — ready or not (*shoot and flag*,
///    Steven 2026-12-22: the rhythm is kept and a bad frame is dropped
///    afterwards; the pause button is how the person stops the rhythm). Every
///    cycle is also a measurement of how long the person really needed, and
///    the countdown eases toward that.
///
/// **Changing pace is fine; changing it quickly is not.** Two things keep the
/// countdown from lurching:
///
/// - the pace it eases toward is the **median of the last few measurements**,
///   so one slow step — a kerb, a passer-by — moves it not at all;
/// - each shot may move the countdown by at most `maxChangePerShot` of
///   itself (10 %, a starting value for the field).
///
/// ### How a cycle is measured
///
/// The app fires the shutter, so the gaps between shots only echo its own
/// countdown: a person who has slowed down would never be noticed. What is
/// measured instead is **when the person became ready** — aligned and steady,
/// having moved since the last shot:
///
/// - *Ready before the beat, and still ready at it:* they needed the time it
///   took them to get ready, plus the hold. That is the sample; if it is less
///   than the countdown, the countdown has slack and tightens.
/// - *Not ready at the beat:* the frame goes anyway. The moment they do come
///   ready finishes the step that frame was for, and the sample is the
///   shorter of two readings of it — that moment measured from the start of
///   the frame's own cycle (plus the hold), and the time since they were last
///   ready. One is right for someone who steps on the click, the other for
///   someone walking to their own rhythm; the shorter is right for both.
///
/// A person standing still produces no sample at all, so a cadence never
/// collapses because nobody moved.
///
/// A value type with no clock and no I/O: the caller hands in each reading
/// and the time it was taken at.
public struct ShapeGuideCadence: Equatable, Sendable {

    public struct Settings: Codable, Equatable, Sendable {
        /// How many shots set the pace — the opening frame and the gaps after
        /// it. Four shots are three gaps, and a median of three ignores one
        /// odd one.
        public var paceShots: Int
        /// How long the person must hold ready before a pace-setting frame is
        /// taken, and the margin a following cycle leaves them before a beat.
        public var readyHold: Double
        /// The opening frame goes after this long even if the person never
        /// reads as ready — a run must not sit on a first frame it cannot
        /// justify.
        public var openingTimeout: Double
        /// A pace-setting frame goes after this long without one, flagged.
        public var paceTimeout: Double
        /// The countdown's own limits, in seconds.
        public var minimumInterval: Double
        public var maximumInterval: Double
        /// The most one shot may move the countdown, as a fraction of it.
        public var maxChangePerShot: Double
        /// How many recent measurements the pace is the median of.
        public var paceWindow: Int
        /// The countdown when no pace could be measured (every pace-setting
        /// gap had a pause in it) — the brief's own example cycle.
        public var fallbackInterval: Double

        public init(
            paceShots: Int = 4,
            readyHold: Double = 1.0,
            openingTimeout: Double = 4,
            paceTimeout: Double = 10,
            minimumInterval: Double = 2,
            maximumInterval: Double = 20,
            maxChangePerShot: Double = 0.10,
            paceWindow: Int = 3,
            fallbackInterval: Double = 5
        ) {
            self.paceShots = max(2, paceShots)
            self.readyHold = max(0, readyHold)
            self.openingTimeout = openingTimeout
            self.paceTimeout = paceTimeout
            self.minimumInterval = minimumInterval
            self.maximumInterval = max(minimumInterval, maximumInterval)
            self.maxChangePerShot = max(0, maxChangePerShot)
            self.paceWindow = max(1, paceWindow)
            self.fallbackInterval = fallbackInterval
        }

        public static let standard = Settings()
    }

    public enum Phase: String, Codable, Equatable, Sendable {
        case idle
        /// The first few shots: taken when the person is ready.
        case settingPace
        /// The countdown is running and easing toward the person's pace.
        case following
        case paused
    }

    /// One frame, as the cadence saw it.
    public struct Shot: Equatable, Sendable {
        /// 0-based.
        public var index: Int
        public var time: Date
        /// Whether the person was aligned and steady at the shutter.
        public var ready: Bool
        /// Taken while the pace was still being set.
        public var settingPace: Bool
        /// The countdown this frame ran on, in seconds. Nil while setting pace.
        public var interval: Double?
        /// Real seconds since the frame before, with any pause taken out.
        public var gap: Double?
        /// Seconds the shoot stood paused between the frame before and this one.
        public var pausedBefore: Double
        /// The pace the countdown is easing toward, once there is one.
        public var pace: Double?
    }

    /// What the viewfinder draws.
    public enum Countdown: Equatable, Sendable {
        /// Setting the pace: which shot is next, and how much of the ready
        /// hold is done (0…1; 0 while the person is not ready).
        case settingPace(shot: Int, of: Int, hold: Double)
        /// Following: seconds to the next frame, of this many.
        case beat(remaining: Double, interval: Double)
        case paused
    }

    public let settings: Settings
    public private(set) var phase: Phase = .idle
    /// The countdown's current length. Nil until the pace is set.
    public private(set) var interval: Double?
    /// Frames taken so far.
    public private(set) var shotCount = 0
    /// The measurements the pace is taken from, oldest first.
    public private(set) var samples: [Double] = []

    private var cycleStart: Date?
    private var lastShotAt: Date?
    /// Start of the ready stretch the person is in, if they are in one.
    private var readySince: Date?
    /// Whether the person has been seen not-ready since the cycle began.
    private var movedThisCycle = false
    /// Whether the current ready stretch began after a move in this cycle and
    /// has not been spent finishing an earlier frame's step.
    private var stretchIsFresh = false
    /// When the person last came ready after moving.
    private var lastTransition: Date?
    /// The last frame went while the person was not ready; the next time they
    /// come ready finishes that frame's step.
    private var awaitingLateReady = false
    /// Start of the cycle of the frame `awaitingLateReady` is about.
    private var lateCycleStart: Date?
    private var paceGaps: [Double] = []
    private var pausedAt: Date?
    private var pausedInCycle: Double = 0
    private var phaseBeforePause: Phase = .settingPace

    public init(settings: Settings = .standard) {
        self.settings = settings
    }

    /// The pace the countdown is easing toward: the median of the recent
    /// measurements.
    public var pace: Double? {
        Self.median(Array(samples.suffix(settings.paceWindow)))
    }

    /// Arms the cadence for a run. The opening frame is taken as soon as the
    /// person holds ready — they framed it before they pressed the shutter.
    public mutating func start(at time: Date) {
        self = ShapeGuideCadence(settings: settings)
        phase = .settingPace
        cycleStart = time
    }

    public mutating func stop() {
        phase = .idle
        cycleStart = nil
        pausedAt = nil
    }

    /// One reading: is the person ready — aligned and steady — at `time`?
    /// Returns "take the frame now", and goes on saying so until `fired`
    /// confirms one went, because the caller can be unable to (a capture
    /// still in flight).
    public mutating func tick(ready: Bool, at time: Date) -> Bool {
        guard phase == .settingPace || phase == .following, let cycleStart else { return false }

        if ready {
            if readySince == nil {
                readySince = time
                if movedThisCycle || shotCount == 0 { cameReady(at: time) }
            }
        } else {
            readySince = nil
            stretchIsFresh = false
            movedThisCycle = true
        }

        let waited = time.timeIntervalSince(cycleStart)
        switch phase {
        case .settingPace:
            let held = readySince.map { time.timeIntervalSince($0) } ?? 0
            if shotCount == 0 {
                return (ready && held >= settings.readyHold) || waited >= settings.openingTimeout
            }
            if ready, stretchIsFresh, held >= settings.readyHold { return true }
            return waited >= settings.paceTimeout
        case .following:
            return waited >= (interval ?? settings.fallbackInterval)
        case .idle, .paused:
            return false
        }
    }

    /// The person came ready after moving.
    private mutating func cameReady(at time: Date) {
        if awaitingLateReady {
            // This finishes the step of a frame that has already gone; it is
            // not a head start on the next one.
            awaitingLateReady = false
            if phase == .following {
                var readings: [Double] = []
                if let start = lateCycleStart {
                    readings.append(time.timeIntervalSince(start) + settings.readyHold)
                }
                if let previous = lastTransition {
                    readings.append(time.timeIntervalSince(previous))
                }
                if let sample = readings.min() { add(sample: sample) }
            }
            stretchIsFresh = false
        } else {
            stretchIsFresh = true
        }
        lastTransition = time
    }

    /// A frame went, at `time`. `ready` is what was true at the shutter.
    @discardableResult
    public mutating func fired(at time: Date, ready: Bool) -> Shot {
        let start = cycleStart ?? time
        let gap = lastShotAt.map { max(0, time.timeIntervalSince($0) - pausedInCycle) }
        let wasSettingPace = phase == .settingPace || (phase == .paused && phaseBeforePause == .settingPace)
        let ranOn = wasSettingPace ? nil : interval

        if wasSettingPace {
            // A gap with a pause in it says nothing about anyone's pace.
            if let gap, pausedInCycle == 0 { paceGaps.append(gap) }
            shotCount += 1
            if shotCount >= settings.paceShots {
                let baseline = Self.median(paceGaps) ?? settings.fallbackInterval
                interval = clamp(baseline)
                samples = paceGaps.map(clamp)
                if phase == .settingPace { phase = .following } else { phaseBeforePause = .following }
            }
        } else {
            if ready, stretchIsFresh, let since = readySince, pausedInCycle == 0 {
                add(sample: since.timeIntervalSince(start) + settings.readyHold)
            }
            shotCount += 1
            ease()
        }

        awaitingLateReady = !ready
        lateCycleStart = ready ? nil : start
        lastShotAt = time
        cycleStart = time
        movedThisCycle = false
        stretchIsFresh = false
        let paused = pausedInCycle
        pausedInCycle = 0

        return Shot(
            index: shotCount - 1, time: time, ready: ready, settingPace: wasSettingPace,
            interval: ranOn, gap: gap, pausedBefore: paused, pace: pace)
    }

    /// Stops the rhythm. Nothing is taken and nothing is measured until
    /// `resume`.
    public mutating func pause(at time: Date) {
        guard phase == .settingPace || phase == .following else { return }
        phaseBeforePause = phase
        phase = .paused
        pausedAt = time
    }

    /// Picks the rhythm back up with a whole countdown ahead: the person is
    /// re-framing, and a beat a second after Resume would be a wasted frame.
    /// The time spent paused is kept out of every pace measurement.
    public mutating func resume(at time: Date) {
        guard phase == .paused else { return }
        if let pausedAt { pausedInCycle += max(0, time.timeIntervalSince(pausedAt)) }
        pausedAt = nil
        phase = phaseBeforePause
        cycleStart = time
        readySince = nil
        stretchIsFresh = false
        // While the pace is being set, the first hold after Resume counts as a
        // fresh one — the person may well resume already on the guide.
        movedThisCycle = phase == .settingPace
        lastTransition = nil
        awaitingLateReady = false
        lateCycleStart = nil
    }

    /// What the viewfinder should show at `time`.
    public func countdown(at time: Date) -> Countdown? {
        switch phase {
        case .idle:
            return nil
        case .paused:
            return .paused
        case .settingPace:
            var hold = 0.0
            if let since = readySince, shotCount == 0 || stretchIsFresh, settings.readyHold > 0 {
                hold = min(max(time.timeIntervalSince(since) / settings.readyHold, 0), 1)
            }
            return .settingPace(shot: shotCount + 1, of: settings.paceShots, hold: hold)
        case .following:
            let length = interval ?? settings.fallbackInterval
            let waited = cycleStart.map { time.timeIntervalSince($0) } ?? 0
            return .beat(remaining: max(0, length - waited), interval: length)
        }
    }

    // MARK: - The follower

    private mutating func add(sample: Double) {
        guard sample.isFinite, sample > 0 else { return }
        samples.append(clamp(sample))
        // Only the window is ever read; keep a little more for the log.
        if samples.count > max(settings.paceWindow * 4, 12) {
            samples.removeFirst(samples.count - max(settings.paceWindow * 4, 12))
        }
    }

    /// Moves the countdown toward the pace, by no more than the limit.
    private mutating func ease() {
        guard let current = interval, let pace else { return }
        let limit = current * settings.maxChangePerShot
        let step = min(max(pace - current, -limit), limit)
        interval = clamp(current + step)
    }

    private func clamp(_ seconds: Double) -> Double {
        min(max(seconds, settings.minimumInterval), settings.maximumInterval)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
