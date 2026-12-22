import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Shape guide — the capture half of Shape-mation (Readia backlog #131,
// `docs/shape-guide-capture.md`). A handheld interval shoot in which the
// camera says where the subject should sit and how big, watches where it
// actually is, and makes the difference obvious before each frame.
//
// Everything in this folder is the decision side: geometry, tolerances, the
// pace follower, the plan and the per-frame record. No camera, no Vision, no
// clock of its own — every function takes the measurement and the time it is
// given, which is what lets the whole of it run under `swift test`.

/// Where the subject should sit in the picture, and how big.
///
/// **Relative to the frame, never in screen points.** The guide is set on a
/// viewfinder a few hundred points wide, compared against a tracker running
/// on a preview buffer, stored in a plan, and read back on another device:
/// only a fraction of the frame survives all four. The frame is the *upright*
/// picture — the way the still will be shown — with the **origin at the
/// top-left**, x to the right and y down, each axis 0…1 of its own edge.
public struct ShapeGuide: Codable, Equatable, Sendable {

    /// What the guide was made from. It changes how the guide is drawn and
    /// nothing about how it is compared: every kind is its bounds.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// A subject picked in the picture; the bounds are the subject's own.
        case subject
        /// A rectangle the person drew.
        case rectangle
        /// A circle or ellipse the person drew.
        case ellipse
    }

    public var kind: Kind
    public var centerX: Double
    public var centerY: Double
    public var width: Double
    public var height: Double

    public init(kind: Kind, centerX: Double, centerY: Double, width: Double, height: Double) {
        self.kind = kind
        self.centerX = centerX
        self.centerY = centerY
        self.width = width
        self.height = height
    }

    /// The smallest and largest a guide's edge may be, as a fraction of the
    /// frame. Below the floor a tracker has nothing to hold; above the
    /// ceiling the subject has left the frame.
    public static let edgeRange: ClosedRange<Double> = 0.02...1.0

    /// One number for "how big": the side of the square with the guide's
    /// area. A subject seen from round the corner changes its proportions,
    /// and its area follows the distance better than either edge alone.
    public var extent: Double { (max(width, 0) * max(height, 0)).squareRoot() }

    /// The same guide with its edges inside `edgeRange` and the whole of it
    /// inside the frame — what a drag or a pinch is passed through.
    public func clamped() -> ShapeGuide {
        var guide = self
        guide.width = min(max(width, Self.edgeRange.lowerBound), Self.edgeRange.upperBound)
        guide.height = min(max(height, Self.edgeRange.lowerBound), Self.edgeRange.upperBound)
        guide.centerX = min(max(centerX, guide.width / 2), 1 - guide.width / 2)
        guide.centerY = min(max(centerY, guide.height / 2), 1 - guide.height / 2)
        return guide
    }

    /// The guide grown or shrunk about its own centre — the pinch, while the
    /// guide is being set.
    public func scaled(by factor: Double) -> ShapeGuide {
        guard factor.isFinite, factor > 0 else { return self }
        var guide = self
        guide.width = width * factor
        guide.height = height * factor
        return guide.clamped()
    }

    /// The guide moved by a fraction of the frame — the drag.
    public func moved(byX dx: Double, y dy: Double) -> ShapeGuide {
        var guide = self
        guide.centerX += dx
        guide.centerY += dy
        return guide.clamped()
    }

    #if canImport(CoreGraphics)
    /// The guide's bounds in the unit frame (top-left origin).
    public var rect: CGRect {
        CGRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    public init(kind: Kind, rect: CGRect) {
        self.init(kind: kind, centerX: Double(rect.midX), centerY: Double(rect.midY),
                  width: Double(rect.width), height: Double(rect.height))
    }
    #endif

    /// The guide between two others: centre in a straight line, size along a
    /// *ratio* (`fraction` 0 is `self`, 1 is `other`).
    ///
    /// Size goes geometrically because that is how a subject grows on an
    /// approach: each step closer multiplies it. A straight line between 12 %
    /// and 67 % of the frame would spend most of the leg barely changing and
    /// then balloon; the ratio gives every frame the same share of the growth.
    public func interpolated(to other: ShapeGuide, fraction: Double) -> ShapeGuide {
        let t = min(max(fraction, 0), 1)
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        func geometric(_ a: Double, _ b: Double) -> Double {
            guard a > 0, b > 0 else { return lerp(a, b) }
            return a * pow(b / a, t)
        }
        return ShapeGuide(
            kind: t < 1 ? kind : other.kind,
            centerX: lerp(centerX, other.centerX),
            centerY: lerp(centerY, other.centerY),
            width: geometric(width, other.width),
            height: geometric(height, other.height))
    }
}

// MARK: - Tolerances

/// How close is close enough.
///
/// **Starting values, to be tuned on a real walk** (the brief leaves them as
/// an open question). They are sized against the one measured case there is:
/// twelve unguided frames in which the subject wandered between 29 % and 51 %
/// across the frame — a drift of ±11 % — so 3.5 % is a third of the fault the
/// mode exists to stop, and well above a tracker's own jitter.
public struct ShapeGuideTolerance: Codable, Equatable, Sendable {
    /// How far the subject's centre may sit from the target's, as a fraction
    /// of the frame.
    public var position: Double
    /// How far the subject's size may be from the target's, as a ratio: 0.10
    /// accepts anything between 1/1.10 and 1.10 times the target's extent.
    public var size: Double
    /// How far off level the horizon may be, in degrees, before a frame is
    /// flagged for it. Level is a guide, never a gate.
    public var levelDegrees: Double

    public init(position: Double = 0.035, size: Double = 0.10, levelDegrees: Double = 2.0) {
        self.position = position
        self.size = size
        self.levelDegrees = levelDegrees
    }

    public static let standard = ShapeGuideTolerance()
}

// MARK: - Alignment

/// The difference between where the subject is and where it should be.
public struct ShapeGuideAlignment: Equatable, Sendable {

    /// Which way to move to close the gap — the words under the markers.
    public enum Nudge: String, Equatable, Sendable, CaseIterable {
        case aimLeft, aimRight, aimUp, aimDown, stepCloser, stepBack

        /// What the viewfinder says.
        public var label: String {
            switch self {
            case .aimLeft: return "Aim left"
            case .aimRight: return "Aim right"
            case .aimUp: return "Aim up"
            case .aimDown: return "Aim down"
            case .stepCloser: return "Step closer"
            case .stepBack: return "Step back"
            }
        }
    }

    /// Subject centre minus target centre, as fractions of the frame: +x is
    /// the subject sitting right of the target, +y below it.
    public var offsetX: Double
    public var offsetY: Double
    /// Subject extent ÷ target extent. Above 1 the subject is too big.
    public var sizeRatio: Double
    public var positionAligned: Bool
    public var sizeAligned: Bool

    public var isAligned: Bool { positionAligned && sizeAligned }
    /// How far apart the two centres are, as a fraction of the frame.
    public var positionError: Double { (offsetX * offsetX + offsetY * offsetY).squareRoot() }

    /// `comparesSize` false holds the subject to its **place** only: the
    /// size is still measured and recorded, but it is never out of tolerance.
    /// That is an approach shot without a plan — the subject is meant to grow,
    /// frame after frame, and only its drift across the picture is the fault.
    public init(measured: ShapeGuide, target: ShapeGuide, tolerance: ShapeGuideTolerance = .standard,
                comparesSize: Bool = true) {
        offsetX = measured.centerX - target.centerX
        offsetY = measured.centerY - target.centerY
        let targetExtent = target.extent
        sizeRatio = targetExtent > 0 ? measured.extent / targetExtent : 1
        let distance = (offsetX * offsetX + offsetY * offsetY).squareRoot()
        positionAligned = distance <= tolerance.position
        sizeAligned = !comparesSize || (sizeRatio > 0 && abs(log(sizeRatio)) <= log(1 + tolerance.size))
    }

    /// The corrections that would close the gap, biggest first. Empty when
    /// aligned.
    ///
    /// Aiming is stated as the camera's move, not the subject's: a subject
    /// sitting right of its target comes back by turning the camera *right*,
    /// which slides the picture left. Size is stated as the feet's move.
    public func nudges(tolerance: ShapeGuideTolerance = .standard) -> [Nudge] {
        var ranked: [(Nudge, Double)] = []
        if !positionAligned {
            // Each axis against the share of the tolerance it uses up, so a
            // subject a hair off sideways and far off vertically says "aim
            // down" first.
            let share = tolerance.position / 2.0.squareRoot()
            if abs(offsetX) > share {
                ranked.append((offsetX > 0 ? .aimRight : .aimLeft, abs(offsetX) / max(tolerance.position, 1e-9)))
            }
            if abs(offsetY) > share {
                ranked.append((offsetY > 0 ? .aimDown : .aimUp, abs(offsetY) / max(tolerance.position, 1e-9)))
            }
        }
        if !sizeAligned, sizeRatio > 0 {
            let over = abs(log(sizeRatio)) / max(log(1 + tolerance.size), 1e-9)
            ranked.append((sizeRatio < 1 ? .stepCloser : .stepBack, over))
        }
        return ranked.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

// MARK: - Flags

/// Why a frame was flagged. A flagged frame is still a frame: the shoot keeps
/// its rhythm and the person decides afterwards what to drop.
///
/// Timing is deliberately not here. A beat that came late or early is the
/// pace follower's to absorb; a flag is about what is in the picture.
public struct ShapeGuideFlags: OptionSet, Codable, Equatable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The subject's centre was outside the position tolerance.
    public static let position = ShapeGuideFlags(rawValue: 1 << 0)
    /// The subject's size was outside the size tolerance.
    public static let size = ShapeGuideFlags(rawValue: 1 << 1)
    /// The camera was moving when the shutter went.
    public static let steadiness = ShapeGuideFlags(rawValue: 1 << 2)
    /// The horizon was further off level than the tolerance.
    public static let level = ShapeGuideFlags(rawValue: 1 << 3)
    /// The tracker had lost the subject, so nothing could be compared.
    public static let trackingLost = ShapeGuideFlags(rawValue: 1 << 4)

    private static let names: [(ShapeGuideFlags, String)] = [
        (.position, "position"), (.size, "size"), (.steadiness, "steadiness"),
        (.level, "level"), (.trackingLost, "trackingLost"),
    ]

    /// The reasons, in a fixed order, as the words the sidecar stores.
    public var reasons: [String] { Self.names.filter { contains($0.0) }.map(\.1) }

    public init(reasons: [String]) {
        var flags: ShapeGuideFlags = []
        for (flag, name) in Self.names where reasons.contains(name) { flags.insert(flag) }
        self = flags
    }

    // Stored as words, not a bit mask: the sidecar is read by eye on a
    // walk-through of a shoot, and `["position","steadiness"]` says what a 5
    // does not. An unknown word from a later build is ignored, not fatal.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(reasons: try container.decode([String].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(reasons)
    }

    /// The flags for one frame, from what was true at the shutter.
    ///
    /// - `alignment` is nil when the tracker had no subject to compare.
    /// - `levelDegrees` is nil when there was no level reading (a phone lying
    ///   flat has no horizon) — no reading is not a fault.
    /// - `follows` is false for a guide used as an outline only: a drawn
    ///   shape each new subject is framed into by eye, with nothing followed.
    ///   Nothing was being compared, so nothing about framing can be flagged
    ///   — and "tracking lost" would be untrue of a shoot that never tracked.
    public static func evaluate(
        alignment: ShapeGuideAlignment?,
        steady: Bool,
        levelDegrees: Double?,
        tolerance: ShapeGuideTolerance = .standard,
        follows: Bool = true
    ) -> ShapeGuideFlags {
        var flags: ShapeGuideFlags = []
        if follows {
            if let alignment {
                if !alignment.positionAligned { flags.insert(.position) }
                if !alignment.sizeAligned { flags.insert(.size) }
            } else {
                flags.insert(.trackingLost)
            }
        }
        if !steady { flags.insert(.steadiness) }
        if let levelDegrees, abs(levelDegrees) > tolerance.levelDegrees { flags.insert(.level) }
        return flags
    }
}
