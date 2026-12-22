import XCTest
@testable import LetsLapseKit

/// Shape guide — the capture half of Shape-mation (#131): the guide and its
/// tolerances, the countdown that follows the person, the plan's eased
/// targets, and the per-frame record.
final class ShapeGuideTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    private func guide(_ x: Double, _ y: Double, _ w: Double, _ h: Double,
                       _ kind: ShapeGuide.Kind = .subject) -> ShapeGuide {
        ShapeGuide(kind: kind, centerX: x, centerY: y, width: w, height: h)
    }

    // MARK: - Guide geometry

    func testAGuideStaysInsideTheFrame() {
        let clamped = guide(0.98, -0.2, 0.4, 0.001).clamped()
        XCTAssertEqual(clamped.centerX, 0.8, accuracy: 1e-9)
        XCTAssertEqual(clamped.height, ShapeGuide.edgeRange.lowerBound, accuracy: 1e-9)
        XCTAssertEqual(clamped.centerY, clamped.height / 2, accuracy: 1e-9)
    }

    func testPinchScalesAboutTheCentre() {
        let base = guide(0.5, 0.5, 0.2, 0.3)
        let bigger = base.scaled(by: 1.5)
        XCTAssertEqual(bigger.centerX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(bigger.width, 0.3, accuracy: 1e-9)
        XCTAssertEqual(bigger.height, 0.45, accuracy: 1e-9)
        // A nonsense factor changes nothing.
        XCTAssertEqual(base.scaled(by: 0), base)
        XCTAssertEqual(base.scaled(by: .nan), base)
    }

    func testSizeIsInterpolatedAsARatio() {
        // 10 % to 40 % of the frame: halfway through, the subject has doubled
        // — not reached 25 %.
        let small = guide(0.3, 0.5, 0.10, 0.10)
        let large = guide(0.5, 0.5, 0.40, 0.40)
        let middle = small.interpolated(to: large, fraction: 0.5)
        XCTAssertEqual(middle.width, 0.20, accuracy: 1e-9)
        XCTAssertEqual(middle.centerX, 0.40, accuracy: 1e-9)
        XCTAssertEqual(small.interpolated(to: large, fraction: 0), small)
        XCTAssertEqual(small.interpolated(to: large, fraction: 1), large)
    }

    // MARK: - Alignment

    func testAlignmentWithinToleranceIsAligned() {
        let target = guide(0.5, 0.5, 0.2, 0.3)
        let close = ShapeGuideAlignment(measured: guide(0.52, 0.49, 0.21, 0.31), target: target)
        XCTAssertTrue(close.isAligned)
        XCTAssertTrue(close.nudges().isEmpty)
    }

    func testNudgesSayWhichWayToMoveBiggestFirst() {
        let target = guide(0.5, 0.5, 0.2, 0.2)
        // Subject well right of the target and a little small.
        let off = ShapeGuideAlignment(measured: guide(0.70, 0.5, 0.17, 0.17), target: target)
        XCTAssertFalse(off.positionAligned)
        XCTAssertFalse(off.sizeAligned)
        XCTAssertEqual(off.nudges().first, .aimRight)
        XCTAssertTrue(off.nudges().contains(.stepCloser))

        // Too big and above the target.
        let big = ShapeGuideAlignment(measured: guide(0.5, 0.30, 0.3, 0.3), target: target)
        XCTAssertTrue(big.nudges().contains(.stepBack))
        XCTAssertTrue(big.nudges().contains(.aimUp))
    }

    /// An approach without a plan: the subject is meant to grow, so only its
    /// place is held.
    func testPlaceOnlyLetsTheSubjectGrow() {
        let target = guide(0.5, 0.5, 0.12, 0.12)
        let grown = guide(0.51, 0.5, 0.60, 0.60)
        XCTAssertFalse(ShapeGuideAlignment(measured: grown, target: target).isAligned)
        let placeOnly = ShapeGuideAlignment(measured: grown, target: target, comparesSize: false)
        XCTAssertTrue(placeOnly.isAligned)
        XCTAssertEqual(placeOnly.sizeRatio, 5, accuracy: 1e-9)
        XCTAssertTrue(placeOnly.nudges().isEmpty)
        // Drift across the picture is still the fault it always was.
        let drifted = ShapeGuideAlignment(measured: guide(0.62, 0.5, 0.6, 0.6), target: target, comparesSize: false)
        XCTAssertEqual(drifted.nudges(), [.aimRight])
        XCTAssertEqual(
            ShapeGuideFlags.evaluate(alignment: drifted, steady: true, levelDegrees: nil), [.position])
    }

    func testTheReferenceShootsDriftIsFarOutsideTolerance() {
        // The brief's measured case: the mast between 29 % and 51 % across.
        let target = guide(0.40, 0.5, 0.1, 0.12)
        for x in [0.29, 0.51] {
            XCTAssertFalse(ShapeGuideAlignment(measured: guide(x, 0.5, 0.1, 0.12), target: target).isAligned)
        }
    }

    // MARK: - Flags

    func testFlagsNameEveryReason() {
        let target = guide(0.5, 0.5, 0.2, 0.2)
        let off = ShapeGuideAlignment(measured: guide(0.7, 0.5, 0.4, 0.4), target: target)
        let flags = ShapeGuideFlags.evaluate(alignment: off, steady: false, levelDegrees: 5)
        XCTAssertEqual(flags, [.position, .size, .steadiness, .level])

        XCTAssertEqual(ShapeGuideFlags.evaluate(alignment: nil, steady: true, levelDegrees: nil), [.trackingLost])

        let clean = ShapeGuideAlignment(measured: target, target: target)
        // No level reading is not a fault.
        XCTAssertTrue(ShapeGuideFlags.evaluate(alignment: clean, steady: true, levelDegrees: nil).isEmpty)
        // An outline-only guide follows nothing, so only the camera itself
        // can be at fault.
        XCTAssertEqual(
            ShapeGuideFlags.evaluate(alignment: nil, steady: false, levelDegrees: 0, follows: false),
            [.steadiness])
    }

    func testFlagsAreStoredAsWords() throws {
        let flags: ShapeGuideFlags = [.size, .trackingLost]
        let data = try JSONEncoder().encode(flags)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["size","trackingLost"]"#)
        XCTAssertEqual(try JSONDecoder().decode(ShapeGuideFlags.self, from: data), flags)
        // A word from a later build is ignored, not fatal.
        let later = try JSONDecoder().decode(ShapeGuideFlags.self, from: Data(#"["position","occluded"]"#.utf8))
        XCTAssertEqual(later, [.position])
    }

    // MARK: - Cadence

    /// Drives a cadence the way the app does — a tick every 50 ms — through a
    /// person who steps on the click and needs `need(step)` seconds to move
    /// and settle. A click that comes mid-step does not restart the step:
    /// they finish it, hold, and step again on the next click.
    private func walk(
        _ cadence: inout ShapeGuideCadence,
        from start: Double = 0,
        shots: Int,
        need: (Int) -> Double
    ) -> (shots: [ShapeGuideCadence.Shot], end: Double) {
        var taken: [ShapeGuideCadence.Shot] = []
        var time = start
        // A fresh cadence opens on a person already framed; a later call
        // picks the walk up with a step just begun.
        var stepStart = start
        var stepNeed = cadence.shotCount == 0 ? 0 : need(cadence.shotCount)
        while taken.count < shots, time < start + 2000 {
            let ready = time - stepStart >= stepNeed
            if cadence.tick(ready: ready, at: at(time)) {
                taken.append(cadence.fired(at: at(time), ready: ready))
                if ready {
                    stepStart = time
                    stepNeed = need(cadence.shotCount)
                }
            }
            time += 0.05
        }
        return (taken, time)
    }

    func testTheFirstShotsSetThePace() {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        XCTAssertEqual(cadence.phase, .settingPace)
        let run = walk(&cadence, shots: 4) { _ in 4.0 }

        // Opening frame after the ready hold; then one per move-and-settle.
        XCTAssertEqual(run.shots[0].time.timeIntervalSince(t0), 1.0, accuracy: 0.1)
        XCTAssertTrue(run.shots.allSatisfy(\.settingPace))
        XCTAssertTrue(run.shots.allSatisfy(\.ready))
        XCTAssertEqual(cadence.phase, .following)
        // Four seconds to settle plus the one-second hold.
        XCTAssertEqual(try XCTUnwrap(cadence.interval), 5.0, accuracy: 0.15)
    }

    func testOnceFollowingTheBeatGoesWhetherOrNotThePersonIsReady() {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 4) { _ in 4.0 }
        let interval = try! XCTUnwrap(cadence.interval)

        // Never ready again: the frames still come, on the beat, flagged by
        // the caller — shoot and flag.
        var time = paced.end
        var fired: [Double] = []
        let lastShot = paced.shots.last!.time.timeIntervalSince(t0)
        while fired.count < 2 {
            if cadence.tick(ready: false, at: at(time)) {
                let shot = cadence.fired(at: at(time), ready: false)
                XCTAssertFalse(shot.ready)
                fired.append(time)
            }
            time += 0.05
        }
        XCTAssertEqual(fired[0] - lastShot, interval, accuracy: 0.1)
    }

    /// The brief's acceptance check: a shoot that slows from about 5 s to
    /// about 7 s a frame shows no sudden change in the countdown.
    func testASustainedSlowdownMovesTheCountdownGradually() throws {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 4) { _ in 4.0 }
        var intervals = [try XCTUnwrap(cadence.interval)]

        // From here the person needs six seconds to settle: a 7 s cycle. One
        // walk, so a step the click interrupts is finished rather than begun
        // again; each frame reports the countdown it ran on.
        let slowed = walk(&cadence, from: paced.end, shots: 30) { _ in 6.0 }
        intervals += slowed.shots.compactMap(\.interval)
        intervals.append(try XCTUnwrap(cadence.interval))
        for (before, after) in zip(intervals, intervals.dropFirst()) {
            XCTAssertLessThanOrEqual(abs(after - before), before * 0.10 + 1e-9,
                                     "the countdown moved more than 10 % in one shot")
        }
        XCTAssertEqual(try XCTUnwrap(intervals.last), 7.0, accuracy: 0.5)
        // And it does not snap back.
        XCTAssertGreaterThan(try XCTUnwrap(intervals.last), 6.4)
    }

    /// The other acceptance check: one unusually slow shot does not
    /// noticeably change the cadence.
    func testOneSlowShotBarelyMovesTheCountdown() throws {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 8) { _ in 4.0 }
        let before = try XCTUnwrap(cadence.interval)

        // One step takes nine seconds — a kerb — then back to four.
        let slowShot = cadence.shotCount
        let run = walk(&cadence, from: paced.end, shots: 6) { $0 == slowShot ? 9.0 : 4.0 }
        _ = run
        XCTAssertEqual(try XCTUnwrap(cadence.interval), before, accuracy: before * 0.05)
    }

    func testAFasterPersonTightensTheCountdown() throws {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 4) { _ in 4.0 }
        let before = try XCTUnwrap(cadence.interval)
        _ = walk(&cadence, from: paced.end, shots: 20) { _ in 2.0 }
        let after = try XCTUnwrap(cadence.interval)
        XCTAssertLessThan(after, before)
        XCTAssertEqual(after, 3.0, accuracy: 0.4)
    }

    func testStandingStillChangesNothing() throws {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 4) { _ in 4.0 }
        let before = try XCTUnwrap(cadence.interval)

        // Ready the whole time, never moving: frames come on the beat, and
        // with no move to time there is nothing to follow.
        var time = paced.end
        var count = 0
        while count < 6 {
            if cadence.tick(ready: true, at: at(time)) {
                cadence.fired(at: at(time), ready: true)
                count += 1
            }
            time += 0.05
        }
        XCTAssertEqual(try XCTUnwrap(cadence.interval), before, accuracy: 1e-9)
    }

    func testAPauseIsKeptOutOfThePace() throws {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        let paced = walk(&cadence, shots: 6) { _ in 4.0 }
        let before = try XCTUnwrap(cadence.interval)

        cadence.pause(at: at(paced.end))
        XCTAssertEqual(cadence.countdown(at: at(paced.end + 1)), .paused)
        // Nothing fires while paused, however long.
        XCTAssertFalse(cadence.tick(ready: true, at: at(paced.end + 60)))

        let resumedAt = paced.end + 120
        cadence.resume(at: at(resumedAt))
        XCTAssertEqual(cadence.phase, .following)
        // A whole countdown lies ahead of the first frame after Resume.
        guard case .beat(let remaining, let interval)? = cadence.countdown(at: at(resumedAt)) else {
            return XCTFail("expected a countdown after resume")
        }
        XCTAssertEqual(remaining, interval, accuracy: 1e-6)

        let run = walk(&cadence, from: resumedAt, shots: 1) { _ in 0 }
        let shot = try XCTUnwrap(run.shots.first)
        XCTAssertEqual(shot.pausedBefore, 120, accuracy: 0.1)
        XCTAssertLessThan(try XCTUnwrap(shot.gap), 20)
        XCTAssertEqual(try XCTUnwrap(cadence.interval), before, accuracy: before * 0.10 + 1e-9)
    }

    func testAnOpeningFrameIsNeverWaitedOnForever() {
        var cadence = ShapeGuideCadence()
        cadence.start(at: at(0))
        XCTAssertFalse(cadence.tick(ready: false, at: at(1)))
        XCTAssertTrue(cadence.tick(ready: false, at: at(4.1)))
        let shot = cadence.fired(at: at(4.1), ready: false)
        XCTAssertFalse(shot.ready)
        XCTAssertTrue(shot.settingPace)
        // The next pace-setting frame has its own timeout.
        XCTAssertFalse(cadence.tick(ready: false, at: at(10)))
        XCTAssertTrue(cadence.tick(ready: false, at: at(14.2)))
    }

    func testTheCountdownReportsWhatTheViewfinderDraws() {
        var cadence = ShapeGuideCadence()
        XCTAssertNil(cadence.countdown(at: at(0)))
        cadence.start(at: at(0))
        _ = cadence.tick(ready: true, at: at(0))
        XCTAssertEqual(cadence.countdown(at: at(0.5)), .settingPace(shot: 1, of: 4, hold: 0.5))
        _ = walk(&cadence, shots: 4) { _ in 4.0 }
        guard case .beat(let remaining, let interval)? = cadence.countdown(at: at(1000)) else {
            return XCTFail("expected a beat")
        }
        XCTAssertEqual(remaining, 0)
        XCTAssertGreaterThan(interval, 0)
    }

    // MARK: - Plan

    private func plan(_ guides: [ShapeGuide], frames: Int = 10) -> ShapeGuidePlan {
        ShapeGuidePlan(name: "Test", createdAt: t0, waypoints: guides.map {
            ShapeGuidePlan.Waypoint(guide: $0, framesToNext: frames, capturedAt: t0)
        })
    }

    func testTheTargetEasesBetweenWaypoints() throws {
        let a = guide(0.30, 0.5, 0.10, 0.10)
        let b = guide(0.50, 0.5, 0.40, 0.40)
        let plan = plan([a, b])
        XCTAssertEqual(plan.waypointFrames, [0, 10])
        XCTAssertEqual(plan.totalFrames, 11)
        XCTAssertEqual(plan.target(atFrame: 0), a)
        XCTAssertEqual(plan.target(atFrame: 10), b)
        // Past the last waypoint the target holds.
        XCTAssertEqual(plan.target(atFrame: 25), b)

        // Halfway, eased is still halfway — and the size has doubled.
        let middle = try XCTUnwrap(plan.target(atFrame: 5))
        XCTAssertEqual(middle.centerX, 0.40, accuracy: 1e-9)
        XCTAssertEqual(middle.width, 0.20, accuracy: 1e-9)

        // Ease-in-out: the first frame of a leg moves less than the middle one.
        let step = { (frame: Int) -> Double in
            let x0 = plan.target(atFrame: frame)!.centerX
            return plan.target(atFrame: frame + 1)!.centerX - x0
        }
        XCTAssertLessThan(step(0), step(4))
        XCTAssertLessThan(step(9), step(4))
        // And it only ever moves one way.
        for frame in 0..<10 { XCTAssertGreaterThan(step(frame), 0) }
    }

    func testAPlanReportsTheNextWaypoint() throws {
        let plan = plan([guide(0.3, 0.5, 0.1, 0.1), guide(0.4, 0.5, 0.2, 0.2), guide(0.5, 0.5, 0.3, 0.3)], frames: 8)
        let start = try XCTUnwrap(plan.position(atFrame: 0))
        XCTAssertEqual(start.nextWaypoint, 1)
        XCTAssertEqual(start.framesToNext, 8)
        let second = try XCTUnwrap(plan.position(atFrame: 11))
        XCTAssertEqual(second.leg, 1)
        XCTAssertEqual(second.nextWaypoint, 2)
        XCTAssertEqual(second.framesToNext, 5)
        XCTAssertEqual(second.fraction, 3.0 / 8.0, accuracy: 1e-9)
        let end = try XCTUnwrap(plan.position(atFrame: 16))
        XCTAssertNil(end.nextWaypoint)
        XCTAssertFalse(end.isComplete)
        XCTAssertTrue(try XCTUnwrap(plan.position(atFrame: 17)).isComplete)
        XCTAssertFalse(ShapeGuidePlan(name: "One", waypoints: [.init(guide: guide(0.5, 0.5, 0.1, 0.1))]).isShootable)
    }

    func testSpreadingFramesFollowsTheGrowth() {
        // The reference shoot's shape: sideways at 12 %, an approach to 67 %,
        // a pull back to 12 %.
        var plan = plan([
            guide(0.30, 0.5, 0.12, 0.12), guide(0.45, 0.5, 0.13, 0.13),
            guide(0.50, 0.5, 0.67, 0.67), guide(0.50, 0.5, 0.12, 0.12),
        ])
        plan.spreadFrames(total: 45)
        let frames = plan.waypoints.dropLast().map(\.framesToNext)
        XCTAssertEqual(frames.reduce(0, +), 44)
        // The sideways leg gets the fewest frames; the two big size changes
        // share most of them.
        XCTAssertLessThan(frames[0], frames[1])
        XCTAssertLessThan(frames[0], frames[2])
        XCTAssertGreaterThanOrEqual(frames[0], ShapeGuidePlan.framesPerLegRange.lowerBound)
    }

    func testLegNotesFlagAViewpointJumpAndASteepApproach() {
        var plan = plan([guide(0.5, 0.5, 0.19, 0.19), guide(0.5, 0.5, 0.67, 0.67), guide(0.5, 0.5, 0.44, 0.44)], frames: 4)
        plan.waypoints[1].heading = HeadingFix(magnetic: 350, accuracy: 5, timestamp: t0)
        plan.waypoints[2].heading = HeadingFix(magnetic: 110, accuracy: 5, timestamp: t0)
        let notes = plan.legNotes()
        XCTAssertTrue(notes.contains { $0.leg == 0 && $0.kind == .largeGrowth })
        XCTAssertTrue(notes.contains { $0.leg == 1 && $0.kind == .largeTurn })
        XCTAssertEqual(try XCTUnwrap(notes.first { $0.kind == .largeTurn }).amount, 120, accuracy: 1e-9)
    }

    func testHeadingTurnsTakeTheShortWayRound() {
        XCTAssertEqual(HeadingFix.turn(from: 350, to: 10), 20, accuracy: 1e-9)
        XCTAssertEqual(HeadingFix.turn(from: 10, to: 350), -20, accuracy: 1e-9)
        XCTAssertEqual(HeadingFix.turn(from: 0, to: 180), 180, accuracy: 1e-9)
    }

    // MARK: - Route

    /// A fix `metres` north of La Puntilla, Las Palmas.
    private func fix(north metres: Double, east: Double = 0, accuracy: Double = 5) -> GeoFix {
        let latitude = 28.1496 + metres / 111_195.0
        let longitude = -15.4334 + east / (111_195.0 * cos(28.1496 * .pi / 180))
        return GeoFix(latitude: latitude, longitude: longitude, horizontalAccuracy: accuracy, timestamp: t0)
    }

    func testDistanceAndBearing() {
        let a = fix(north: 0), b = fix(north: 150)
        XCTAssertEqual(a.distance(to: b), 150, accuracy: 0.5)
        XCTAssertEqual(a.bearing(to: b), 0, accuracy: 0.1)
        XCTAssertEqual(a.bearing(to: fix(north: 0, east: 80)), 90, accuracy: 0.1)
    }

    func testRouteProgressPlacesAFixOnItsLeg() throws {
        var plan = plan([guide(0.5, 0.5, 0.10, 0.10), guide(0.5, 0.5, 0.40, 0.40)], frames: 20)
        plan.waypoints[0].location = fix(north: 0)
        plan.waypoints[1].location = fix(north: 120)

        let progress = try XCTUnwrap(plan.routeProgress(for: fix(north: 60, east: 4)))
        XCTAssertEqual(progress.leg, 0)
        XCTAssertEqual(progress.fraction, 0.5, accuracy: 0.01)
        XCTAssertEqual(progress.offRoute, 4, accuracy: 0.2)
        XCTAssertEqual(progress.distanceToNext, 60, accuracy: 0.5)
        XCTAssertEqual(progress.expectedFrame, 10, accuracy: 0.1)
        XCTAssertEqual(progress.expectedGuide.width, 0.20, accuracy: 0.005)
    }

    func testRouteProgressDeclinesALooseFix() {
        var plan = plan([guide(0.5, 0.5, 0.1, 0.1), guide(0.5, 0.5, 0.4, 0.4)])
        // No positions at all.
        XCTAssertNil(plan.routeProgress(for: fix(north: 10)))
        plan.waypoints[0].location = fix(north: 0)
        plan.waypoints[1].location = fix(north: 30)
        // A 25 m fix on a 30 m leg places nothing.
        XCTAssertNil(plan.routeProgress(for: fix(north: 15, accuracy: 25)))
        XCTAssertNotNil(plan.routeProgress(for: fix(north: 15, accuracy: 5)))
        XCTAssertNil(plan.routeProgress(for: fix(north: 15, accuracy: -1)))
    }

    func testTheEasingInvertsCleanly() {
        for value in stride(from: 0.0, through: 1.0, by: 0.125) {
            let t = ShapeGuidePlan.inverseEaseInOut(value)
            XCTAssertEqual(ShapeGuidePlan.easeInOut(t), value, accuracy: 1e-6)
        }
    }

    // MARK: - Files

    func testAPlanSurvivesItsFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("guide-plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var plan = plan([guide(0.3, 0.5, 0.1, 0.12, .subject), guide(0.5, 0.45, 0.4, 0.5, .ellipse)], frames: 15)
        plan.waypoints[0].thumbnail = Data([0xFF, 0xD8, 0xFF, 0xD9])
        plan.waypoints[0].location = fix(north: 0, accuracy: 4.5)
        plan.waypoints[0].heading = HeadingFix(magnetic: 212.5, trueNorth: 207.9, accuracy: 10, timestamp: t0)
        let url = directory.appendingPathComponent(ShapeGuidePlan.fileName)
        try plan.write(to: url)
        XCTAssertEqual(try ShapeGuidePlan.load(from: url), plan)
    }

    func testTheGuideLogRoundTripsAndSumsUp() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("guide-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let target = guide(0.4, 0.5, 0.2, 0.2)
        func entry(_ frame: Int, x: Double?, flags: ShapeGuideFlags, interval: Double?) -> ShapeGuideLog.Entry {
            let measured = x.map { guide($0, 0.5, 0.2, 0.2) }
            let alignment = measured.map { ShapeGuideAlignment(measured: $0, target: target) }
            return ShapeGuideLog.Entry(
                frame: frame, captureTime: at(Double(frame) * 5), target: target, measured: measured,
                confidence: measured == nil ? nil : 0.9, flags: flags,
                offsetX: alignment?.offsetX, offsetY: alignment?.offsetY, sizeRatio: alignment?.sizeRatio,
                motion: 0.03, levelDegrees: 0.4, interval: interval, pace: interval, gap: frame == 0 ? nil : 5,
                settingPace: interval == nil, location: fix(north: Double(frame)),
                heading: HeadingFix(magnetic: 90, accuracy: 8, timestamp: at(Double(frame) * 5)))
        }
        let written = [
            entry(0, x: 0.40, flags: [], interval: nil),
            entry(1, x: 0.42, flags: [], interval: 5.0),
            entry(2, x: 0.52, flags: [.position], interval: 5.2),
            entry(3, x: nil, flags: [.trackingLost, .steadiness], interval: 5.4),
        ]
        let writer = try XCTUnwrap(ShapeGuideLogWriter(directory: directory))
        for entry in written { XCTAssertTrue(writer.append(entry)) }
        writer.close()

        let frameURL = directory.appendingPathComponent("frame-00001.jpg")
        let log = try XCTUnwrap(ShapeGuideLog.load(besideFrames: [frameURL]))
        XCTAssertEqual(log.entries, written)
        XCTAssertEqual(log.flaggedFrames, [2, 3])

        let summary = log.summary
        XCTAssertEqual(summary.frames, 4)
        XCTAssertEqual(summary.flagged, 2)
        XCTAssertEqual(summary.byReason, ["position": 1, "trackingLost": 1, "steadiness": 1])
        XCTAssertEqual(try XCTUnwrap(summary.worstOffset), 0.12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.horizontalRange).lowerBound, 0.40, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.horizontalRange).upperBound, 0.52, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.intervalRange).upperBound, 5.4, accuracy: 1e-9)

        // A torn last line costs that line, not the shoot.
        let handle = try FileHandle(forWritingTo: writer.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"frame":4,"captureT"#.utf8))
        try handle.close()
        XCTAssertEqual(try ShapeGuideLog.load(from: writer.url).entries.count, 4)
    }
}
