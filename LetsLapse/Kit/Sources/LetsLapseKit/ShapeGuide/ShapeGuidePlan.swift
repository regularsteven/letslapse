import Foundation

// MARK: - Fixes

/// A position reading, with how far it can be trusted.
///
/// The accuracy rides with the reading on purpose: a phone's GPS error can be
/// larger than one step of a hyperlapse, so nothing here is ever used to place
/// a frame — only to say roughly where on the route the person is — and a
/// reader has to be able to tell a 4 m fix from a 40 m one.
public struct GeoFix: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?
    /// Radius of uncertainty in metres. Negative means the reading is invalid,
    /// as Core Location reports it.
    public var horizontalAccuracy: Double
    public var verticalAccuracy: Double?
    public var timestamp: Date

    public init(latitude: Double, longitude: Double, altitude: Double? = nil,
                horizontalAccuracy: Double, verticalAccuracy: Double? = nil, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
        self.timestamp = timestamp
    }

    public var isValid: Bool {
        horizontalAccuracy >= 0 && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    private static let earthRadius = 6_371_000.0

    /// Great-circle distance in metres.
    public func distance(to other: GeoFix) -> Double {
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * Self.earthRadius * asin(min(1, a.squareRoot()))
    }

    /// Initial bearing to `other`, degrees clockwise from true north, 0..<360.
    public func bearing(to other: GeoFix) -> Double {
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// This fix in metres east and north of `origin` — a flat-earth patch,
    /// good to centimetres over the few hundred metres a route covers.
    func local(from origin: GeoFix) -> (east: Double, north: Double) {
        let north = (latitude - origin.latitude) * .pi / 180 * Self.earthRadius
        let east = (longitude - origin.longitude) * .pi / 180 * Self.earthRadius
            * cos(origin.latitude * .pi / 180)
        return (east, north)
    }
}

/// A compass reading, with how far it can be trusted.
public struct HeadingFix: Codable, Equatable, Sendable {
    /// Degrees clockwise from magnetic north, 0..<360.
    public var magnetic: Double
    /// Degrees clockwise from true north. Nil when the device could not work
    /// it out (no location to take the declination from).
    public var trueNorth: Double?
    /// The most the reading may be out by, in degrees. Negative means invalid.
    public var accuracy: Double
    public var timestamp: Date

    public init(magnetic: Double, trueNorth: Double? = nil, accuracy: Double, timestamp: Date) {
        self.magnetic = magnetic
        self.trueNorth = trueNorth
        self.accuracy = accuracy
        self.timestamp = timestamp
    }

    public var isValid: Bool { accuracy >= 0 }
    /// True north where there is one, else magnetic.
    public var degrees: Double { trueNorth ?? magnetic }

    /// The smallest turn from `a` to `b`, in degrees, −180…180 (clockwise
    /// positive).
    public static func turn(from a: Double, to b: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }
}

// MARK: - The plan

/// A shoot walked before it is shot: a handful of waypoints along the route,
/// each with the picture from there, where it was, which way the camera
/// faced, and where the subject should sit and how big.
///
/// During the shoot the target is **eased** from one waypoint's guide to the
/// next, frame by frame (`target(atFrame:)`), so the subject drifts and grows
/// on purpose instead of by accident.
///
/// **Frames, not metres, place the target.** Each leg is a number of frames;
/// the frame count says how far through the leg the shoot is. GPS only ever
/// says roughly where the person is on the route (`routeProgress`). The
/// target's *size* is what tells the feet how far to step: if the subject is
/// smaller than the target, step closer.
///
/// One self-contained file — the waypoint pictures ride inside it as JPEG —
/// so a plan stored with its shoot travels wherever the shoot does.
public struct ShapeGuidePlan: Codable, Equatable, Sendable, Identifiable {

    public struct Waypoint: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        /// Where the subject should sit, and how big, seen from here.
        public var guide: ShapeGuide
        /// The picture taken at this waypoint: a small JPEG.
        public var thumbnail: Data?
        public var location: GeoFix?
        public var heading: HeadingFix?
        /// Frames from this waypoint to the next. Ignored on the last one.
        public var framesToNext: Int
        public var capturedAt: Date

        public init(id: UUID = UUID(), guide: ShapeGuide, thumbnail: Data? = nil,
                    location: GeoFix? = nil, heading: HeadingFix? = nil,
                    framesToNext: Int = ShapeGuidePlan.defaultFramesPerLeg,
                    capturedAt: Date = Date()) {
            self.id = id
            self.guide = guide
            self.thumbnail = thumbnail
            self.location = location
            self.heading = heading
            self.framesToNext = max(1, framesToNext)
            self.capturedAt = capturedAt
        }
    }

    /// A leg's frames until someone says otherwise. Four waypoints are three
    /// legs: 36 frames, with the brief's 45-frame field test one tap away.
    public static let defaultFramesPerLeg = 12
    public static let framesPerLegRange: ClosedRange<Int> = 2...120
    /// The file a plan is stored under beside its shoot's frames.
    public static let fileName = "guide-plan.json"

    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var waypoints: [Waypoint]

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), waypoints: [Waypoint] = []) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.waypoints = waypoints
    }

    /// A plan needs somewhere to start and somewhere to go.
    public var isShootable: Bool { waypoints.count >= 2 }

    /// The frame each waypoint falls on. The first is frame 0.
    public var waypointFrames: [Int] {
        var frames: [Int] = []
        var next = 0
        for (index, waypoint) in waypoints.enumerated() {
            frames.append(next)
            if index < waypoints.count - 1 { next += max(1, waypoint.framesToNext) }
        }
        return frames
    }

    /// Frames from the first waypoint to the last, counting both ends.
    public var totalFrames: Int { (waypointFrames.last ?? 0) + (waypoints.isEmpty ? 0 : 1) }

    // MARK: Easing

    /// Ease-in-out: slow away from a waypoint, quickest mid-leg, slow into the
    /// next (smoothstep). Confirmed for the legs between waypoints, 2026-12-22.
    public static func easeInOut(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Where on the plan a frame falls.
    public struct Position: Equatable, Sendable {
        /// The leg's starting waypoint.
        public var leg: Int
        /// 0…1 through the leg, by frame count — before easing.
        public var fraction: Double
        /// The waypoint the shoot is heading for; nil once past the last.
        public var nextWaypoint: Int?
        /// Frames left until that waypoint's frame.
        public var framesToNext: Int
        /// Past the last waypoint: the target holds there.
        public var isComplete: Bool
    }

    public func position(atFrame frame: Int) -> Position? {
        guard !waypoints.isEmpty else { return nil }
        let frames = waypointFrames
        let index = max(0, frame)
        guard waypoints.count >= 2, let last = frames.last, index < last else {
            return Position(leg: max(0, waypoints.count - 1), fraction: 0, nextWaypoint: nil,
                            framesToNext: 0, isComplete: waypoints.count < 2 || index > (frames.last ?? 0))
        }
        let leg = frames.lastIndex { $0 <= index } ?? 0
        let length = frames[leg + 1] - frames[leg]
        return Position(
            leg: leg, fraction: Double(index - frames[leg]) / Double(max(1, length)),
            nextWaypoint: leg + 1, framesToNext: frames[leg + 1] - index, isComplete: false)
    }

    /// The target for one frame of the shoot: the leg's two guides, eased.
    public func target(atFrame frame: Int) -> ShapeGuide? {
        guard let position = position(atFrame: frame) else { return nil }
        let from = waypoints[position.leg].guide
        guard position.leg + 1 < waypoints.count, !position.isComplete, position.nextWaypoint != nil else {
            return from
        }
        return from.interpolated(
            to: waypoints[position.leg + 1].guide, fraction: Self.easeInOut(position.fraction))
    }

    // MARK: Planning help (proposed in the brief, not individually confirmed)

    /// Something about a leg worth a second look before the shoot.
    public struct LegNote: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            /// The subject changes size a great deal between the two
            /// waypoints: every frame of the leg is a long step.
            case largeGrowth
            /// The camera faces a very different way at the two waypoints —
            /// the viewpoint jumps (the reference shoot's 233 → 234).
            case largeTurn
        }
        public var leg: Int
        public var kind: Kind
        /// Size ratio per frame for `largeGrowth`; degrees for `largeTurn`.
        public var amount: Double
    }

    /// The most a subject should grow or shrink in one frame before the leg
    /// is worth more frames: 12 % a frame doubles it in six.
    public static let comfortableGrowthPerFrame = 1.12
    /// A turn between two waypoints beyond which the viewpoint has jumped.
    public static let largeTurnDegrees = 75.0

    public func legNotes() -> [LegNote] {
        guard waypoints.count >= 2 else { return [] }
        var notes: [LegNote] = []
        for leg in 0..<(waypoints.count - 1) {
            let a = waypoints[leg], b = waypoints[leg + 1]
            if a.guide.extent > 0, b.guide.extent > 0 {
                let ratio = b.guide.extent / a.guide.extent
                let perFrame = exp(abs(log(ratio)) / Double(max(1, a.framesToNext)))
                if perFrame > Self.comfortableGrowthPerFrame {
                    notes.append(LegNote(leg: leg, kind: .largeGrowth, amount: perFrame))
                }
            }
            if let h1 = a.heading, let h2 = b.heading, h1.isValid, h2.isValid {
                let turn = abs(HeadingFix.turn(from: h1.degrees, to: h2.degrees))
                if turn > Self.largeTurnDegrees {
                    notes.append(LegNote(leg: leg, kind: .largeTurn, amount: turn))
                }
            }
        }
        return notes
    }

    /// Shares `total` frames between the legs so the subject changes size by
    /// about the same ratio every frame of the shoot — an approach gets more
    /// frames where the subject grows fastest, which is where equal steps on
    /// the ground stop giving equal steps in the picture.
    ///
    /// A leg in which the subject only slides sideways still needs frames, so
    /// every leg's weight also counts how far the centre travels.
    public mutating func spreadFrames(total: Int) {
        let legs = waypoints.count - 1
        guard legs >= 1 else { return }
        let range = Self.framesPerLegRange
        let budget = max(total - 1, legs * range.lowerBound)
        var weights: [Double] = []
        for leg in 0..<legs {
            let a = waypoints[leg].guide, b = waypoints[leg + 1].guide
            let growth = (a.extent > 0 && b.extent > 0) ? abs(log(b.extent / a.extent)) : 0
            let dx = b.centerX - a.centerX, dy = b.centerY - a.centerY
            let travel = (dx * dx + dy * dy).squareRoot()
            // A slide across a third of the frame weighs about the same as
            // the subject doubling.
            weights.append(max(growth + travel * 2, 0.05))
        }
        let sum = weights.reduce(0, +)
        var assigned = weights.map { max(range.lowerBound, Int(($0 / sum * Double(budget)).rounded())) }
        // Rounding leaves a frame or two over or under: settle it on the
        // heaviest leg, where one frame matters least.
        let heaviest = weights.indices.max { weights[$0] < weights[$1] } ?? 0
        assigned[heaviest] = max(range.lowerBound, assigned[heaviest] + budget - assigned.reduce(0, +))
        for leg in 0..<legs {
            waypoints[leg].framesToNext = min(max(assigned[leg], range.lowerBound), range.upperBound)
        }
    }

    // MARK: Rough route guidance

    /// Roughly where on the route a position reading falls.
    public struct RouteProgress: Equatable, Sendable {
        /// The leg the reading is nearest to.
        public var leg: Int
        /// 0…1 along that leg on the ground.
        public var fraction: Double
        /// Metres from the reading to the leg's line.
        public var offRoute: Double
        /// Metres to the next waypoint, and the bearing to it (true north).
        public var distanceToNext: Double
        public var bearingToNext: Double
        /// The frame the plan would be on at this point of the route, undoing
        /// the easing — what a frame counter can be compared with.
        public var expectedFrame: Double
        /// The size the subject would be expected to have here, as a guide.
        public var expectedGuide: ShapeGuide
    }

    /// Places a reading on the route, or declines to.
    ///
    /// **Declines whenever the reading is too loose to mean anything**: no
    /// leg has a position at both ends, or the fix's own uncertainty is more
    /// than a third of the leg it would be placed on. A wrong "you are 60 %
    /// of the way" is worse than none.
    public func routeProgress(for fix: GeoFix) -> RouteProgress? {
        guard fix.isValid, waypoints.count >= 2 else { return nil }
        var best: (leg: Int, fraction: Double, off: Double, length: Double)?
        for leg in 0..<(waypoints.count - 1) {
            guard let a = waypoints[leg].location, let b = waypoints[leg + 1].location,
                  a.isValid, b.isValid else { continue }
            let end = b.local(from: a)
            let point = fix.local(from: a)
            let lengthSquared = end.east * end.east + end.north * end.north
            guard lengthSquared > 1 else { continue }  // waypoints a metre apart say nothing
            let t = min(max((point.east * end.east + point.north * end.north) / lengthSquared, 0), 1)
            let dx = point.east - t * end.east, dy = point.north - t * end.north
            let off = (dx * dx + dy * dy).squareRoot()
            if best == nil || off < best!.off {
                best = (leg, t, off, lengthSquared.squareRoot())
            }
        }
        guard let best else { return nil }
        let worst = max(fix.horizontalAccuracy,
                        waypoints[best.leg].location?.horizontalAccuracy ?? 0,
                        waypoints[best.leg + 1].location?.horizontalAccuracy ?? 0)
        guard worst <= best.length / 3 else { return nil }
        guard let next = waypoints[best.leg + 1].location else { return nil }
        let frames = waypointFrames
        let legFrames = Double(frames[best.leg + 1] - frames[best.leg])
        return RouteProgress(
            leg: best.leg, fraction: best.fraction, offRoute: best.off,
            distanceToNext: fix.distance(to: next), bearingToNext: fix.bearing(to: next),
            expectedFrame: Double(frames[best.leg]) + Self.inverseEaseInOut(best.fraction) * legFrames,
            expectedGuide: waypoints[best.leg].guide.interpolated(
                to: waypoints[best.leg + 1].guide, fraction: best.fraction))
    }

    /// The frame fraction at which the eased leg reaches `value` — the
    /// inverse of `easeInOut`, by bisection (smoothstep is monotonic).
    static func inverseEaseInOut(_ value: Double) -> Double {
        let target = min(max(value, 0), 1)
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if easeInOut(mid) < target { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }

    // MARK: Files

    public static func load(from url: URL) throws -> ShapeGuidePlan {
        try decoder.decode(ShapeGuidePlan.self, from: Data(contentsOf: url))
    }

    public func write(to url: URL) throws {
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(FrameTimestamps.string(from: date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = FrameTimestamps.iso8601.date(from: raw)
                ?? FrameTimestamps.iso8601Plain.date(from: raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "not an ISO-8601 date: \(raw)")
            }
            return date
        }
        return decoder
    }()
}
