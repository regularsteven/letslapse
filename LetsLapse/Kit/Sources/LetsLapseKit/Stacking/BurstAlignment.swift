import Foundation
import Accelerate
import CoreGraphics

/// How a frame of a stack sits against the stack's reference frame: a
/// similarity transform — translation, a small rotation, and the hair of
/// scale a step towards the subject makes — and, when enough of the frame
/// agreed to pin one, the projective transform that refines it.
///
/// Geometry is full-resolution pixels, y-down, origin top-left, about the
/// frame's centre `c`. Content at reference point `p` appears in this frame
/// at `q = A·(p − c) + c + t`, where `A = scale · R(degrees)` and `R` turns
/// **clockwise as displayed** for a positive angle (y-down) — the same sign
/// `FrameRotation` uses. `t = (dx, dy)` is how far the frame's content moved,
/// the same sign `PhaseCorrelator.Shift` and `FramingReview` use.
///
/// `homography`, when present, is the map itself (`q ~ H·p`, row-major 3×3,
/// same pixels) and the four numbers describe it to logs and limits. A hand
/// turning a wide lens changes perspective, not just position: on the
/// 2026-11-21 ultra-wide metro burst the similarity left 0.3–0.6 px between
/// the tiles and the fit, the projective fit 0.1–0.35 px — the difference
/// between a stack that softens the reference's edges and one that doesn't.
public struct StackTransform: Codable, Equatable, Sendable {
    public var dx: Double
    public var dy: Double
    public var degrees: Double
    public var scale: Double
    public var homography: [Double]?

    public init(dx: Double, dy: Double, degrees: Double = 0, scale: Double = 1, homography: [Double]? = nil) {
        self.dx = dx
        self.dy = dy
        self.degrees = degrees
        self.scale = scale
        self.homography = homography
    }

    public static let identity = StackTransform(dx: 0, dy: 0)

    /// The 2×2 part `[[a, −b], [b, a]]` as (a, b).
    var ab: (a: Double, b: Double) {
        let theta = degrees * .pi / 180
        return (scale * cos(theta), scale * sin(theta))
    }

    /// The whole map as a 3×3 (the homography, or the similarity written as one).
    public func matrix(width: Double, height: Double) -> [Double] {
        if let homography { return homography }
        let (a, b) = ab
        let cx = width / 2, cy = height / 2
        // q = A(p − c) + c + t
        return [a, -b, cx + dx - (a * cx - b * cy),
                b, a, cy + dy - (b * cx + a * cy),
                0, 0, 1]
    }

    /// Where reference point `p` shows in this frame.
    public func framePoint(forReference p: CGPoint, width: Double, height: Double) -> CGPoint {
        Self.apply(matrix(width: width, height: height), p)
    }

    /// Where this frame's point `q` belongs in the reference.
    public func referencePoint(forFrame q: CGPoint, width: Double, height: Double) -> CGPoint {
        guard let inverse = Self.invert(matrix(width: width, height: height)) else { return q }
        return Self.apply(inverse, q)
    }

    /// This frame's transform against another frame of the same stack, both
    /// measured against one reference: `q = self(p)`, `n = other(p)`, so
    /// `q = self(other⁻¹(n))`.
    public func relative(to other: StackTransform, width: Double, height: Double) -> StackTransform {
        let (a1, b1) = ab
        let (a2, b2) = other.ab
        let det = a2 * a2 + b2 * b2
        // A = A1 · A2⁻¹, with A2⁻¹ = [[a2, b2], [−b2, a2]] / det.
        let a = (a1 * a2 + b1 * b2) / det
        let b = (b1 * a2 - a1 * b2) / det
        let tx = dx - (a * other.dx - b * other.dy)
        let ty = dy - (b * other.dx + a * other.dy)
        var result = StackTransform(dx: tx, dy: ty, degrees: atan2(b, a) * 180 / .pi, scale: hypot(a, b))
        if homography != nil || other.homography != nil,
           let otherInverse = Self.invert(other.matrix(width: width, height: height)) {
            result.homography = Self.normalised(Self.multiply(matrix(width: width, height: height), otherInverse))
        }
        return result
    }

    /// The same transform for the frame decoded at `factor` of full size —
    /// translation scales, rotation and scale do not.
    public func scaled(by factor: Double) -> StackTransform {
        var result = StackTransform(dx: dx * factor, dy: dy * factor, degrees: degrees, scale: scale)
        if let homography {
            // S·H·S⁻¹ with S = diag(f, f, 1).
            let h = homography
            result.homography = [h[0], h[1], h[2] * factor,
                                 h[3], h[4], h[5] * factor,
                                 h[6] / factor, h[7] / factor, h[8]]
        }
        return result
    }

    static func apply(_ h: [Double], _ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = h[6] * x + h[7] * y + h[8]
        return CGPoint(x: (h[0] * x + h[1] * y + h[2]) / w, y: (h[3] * x + h[4] * y + h[5]) / w)
    }

    static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { out[i * 3 + j] += a[i * 3 + k] * b[k * 3 + j] } } }
        return out
    }

    static func normalised(_ h: [Double]) -> [Double] {
        abs(h[8]) > 1e-15 ? h.map { $0 / h[8] } : h
    }

    static func invert(_ m: [Double]) -> [Double]? {
        let det = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
        guard abs(det) > 1e-15 else { return nil }
        let inverse = [
            (m[4] * m[8] - m[5] * m[7]), -(m[1] * m[8] - m[2] * m[7]), (m[1] * m[5] - m[2] * m[4]),
            -(m[3] * m[8] - m[5] * m[6]), (m[0] * m[8] - m[2] * m[6]), -(m[0] * m[5] - m[2] * m[3]),
            (m[3] * m[7] - m[4] * m[6]), -(m[0] * m[7] - m[1] * m[6]), (m[0] * m[4] - m[1] * m[3]),
        ].map { $0 / det }
        return normalised(inverse)
    }

    /// The largest displacement any corner of a `width × height` frame sees.
    public func maxCornerDisplacement(width: Double, height: Double) -> Double {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: width, y: 0), CGPoint(x: width, y: height), CGPoint(x: 0, y: height)]
        return corners.map { corner in
            let q = framePoint(forReference: corner, width: width, height: height)
            return hypot(Double(q.x - corner.x), Double(q.y - corner.y))
        }.max() ?? 0
    }
}

/// Registers the frames of a stack — a handheld Photo burst, or a window of
/// an interval shoot — to one sharp reference, so they combine as if shot on
/// a tripod (docs/burst-stacking.md).
///
/// It is the framing lock's engine (`PhaseCorrelator`, `FramingLumaDecoder`,
/// docs/framing-lock.md) run on a grid of tiles instead of the whole frame.
/// The bridge case is pure translation and correlates the whole frame; a
/// handheld burst turns a little and steps a little, so one whole-frame shift
/// is not enough. Each tile's phase correlation says where that patch of the
/// reference went; a similarity transform is fitted to the patches by
/// exhaustive two-point consensus, so tiles on a moving subject (a train, a
/// crowd) vote themselves out, and the inliers are refitted by weighted least
/// squares.
///
/// Around that:
/// - the **reference** is the sharpest frame (gradient energy of the
///   log-luma plane at quarter size), not the first;
/// - a frame is **dropped** when it is much softer than the reference
///   (motion blur), when too few tiles agree on one transform, or when the
///   transform is larger than a hand makes — with the reason recorded;
/// - the **crop** is the largest rectangle of the frame's aspect inside every
///   kept frame's footprint, so no edge or empty border reaches the output;
///   a frame that alone would cost more than `minCropFraction` is dropped
///   rather than shrinking the picture for everyone.
public enum BurstAlignment {

    public struct Configuration: Codable, Equatable, Sendable {
        /// Long side of the measurement planes, in pixels.
        public var measurementLongSide: Int = 2048
        /// Tile edge in plane pixels; nil picks from the plane size.
        public var tileSize: Int?
        /// The tile grid is at most this many across and down.
        public var maxTilesAcross: Int = 6
        public var maxTilesDown: Int = 5
        /// A tile whose correlation peak is below this has nothing to say
        /// (flat sky, a wall, a smear).
        public var minTileResponse: Double = 0.08
        /// A tile agrees with a transform when it lands within this many
        /// plane pixels of where the transform puts it.
        public var inlierTolerance: Double = 1.0
        public var minInlierTiles: Int = 5
        public var minInlierFraction: Double = 0.25
        /// A frame softer than this share of the reference's sharpness is
        /// motion-blurred and dropped.
        public var minRelativeSharpness: Double = 0.6
        public var maxRotationDegrees: Double = 5
        public var maxScaleDeviation: Double = 0.03
        /// Fit scale as well as rotation and translation.
        public var allowScale: Bool = true
        /// Refine with a projective transform when at least
        /// `minProjectiveTiles` agreeing tiles span the frame.
        public var projective: Bool = true
        public var minProjectiveTiles: Int = 8
        /// …and only when it moves no corner further than this share of the
        /// frame's diagonal from where the similarity puts it — a homography
        /// pinned by tiles in one corner can swing the far one.
        public var maxProjectiveDeparture: Double = 0.01
        /// The kept area of the frame (crop area ÷ frame area) a single
        /// frame may not push the stack below.
        public var minCropFraction: Double = 0.8
        /// Never drop below this many frames to save crop.
        public var minFrames: Int = 3
        /// Pin the reference instead of choosing the sharpest.
        public var referenceIndex: Int?
        /// How many frames decode and register at once; nil is the
        /// platform's own (two on iOS, up to eight on the Mac). Each holds a
        /// decode, which is what alignment costs in memory.
        public var workers: Int?
        /// A frame with too little texture for tiles falls back to the
        /// whole-frame shift when its response clears this.
        public var minGlobalResponse: Double = 0.15

        public init() {}
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var index: Int
        public var name: String
        public var transform: StackTransform
        public var sharpness: Double
        public var relativeSharpness: Double
        /// Tiles with a usable correlation, and how many agreed.
        public var tiles: Int
        public var inliers: Int
        /// Median correlation response of the agreeing tiles.
        public var response: Double
        /// RMS distance of the agreeing tiles from the fit, full-size pixels.
        public var residual: Double
        public var kept: Bool
        public var dropReason: String?
        /// "similarity", "rigid", "translation" (too little texture for
        /// tiles) or "reference".
        public var model: String
        /// Where this frame and the reference both showed the static scene
        /// (tiles that agreed with both fits), in reference pixels — what
        /// exposure matching and the noise estimate sample, so moving
        /// content can't sway them. Empty when unknown.
        public var staticRegions: [Crop] = []
        /// The agreeing tiles' RMS against a projective fit instead — how
        /// much a homography would buy over the similarity.
        public var projectiveResidual: Double?
    }

    public struct Crop: Codable, Equatable, Sendable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int

        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

        /// The crop for frames decoded at `factor` of full size, kept even.
        public func scaled(by factor: Double) -> Crop {
            guard factor != 1 else { return self }
            let x0 = Int((Double(x) * factor).rounded(.up))
            let y0 = Int((Double(y) * factor).rounded(.up))
            let x1 = Int((Double(x + width) * factor).rounded(.down))
            let y1 = Int((Double(y + height) * factor).rounded(.down))
            return Crop(x: x0, y: y0, width: max(2, (x1 - x0) & ~1), height: max(2, (y1 - y0) & ~1))
        }
    }

    public struct Result: Codable, Equatable, Sendable {
        public var version: Int = 1
        public var referenceIndex: Int
        public var referenceName: String
        /// Full-size frame dimensions the transforms describe.
        public var width: Int
        public var height: Int
        public var frames: [Frame]
        public var crop: Crop
        /// Crop area ÷ frame area.
        public var cropFraction: Double
        public var measureSeconds: Double
        public var configuration: Configuration

        public var kept: [Frame] { frames.filter(\.kept) }
        public var dropped: [Frame] { frames.filter { !$0.kept } }

        /// One line for logs and summaries.
        public var summary: String {
            let drops = dropped
            var line = "aligned \(kept.count) of \(frames.count) to \(referenceName)"
            if !drops.isEmpty {
                let reasons = Dictionary(grouping: drops, by: { $0.dropReason ?? "dropped" })
                    .map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
                line += " · dropped \(drops.count) (\(reasons))"
            }
            let maxShift = kept.map { $0.transform.maxCornerDisplacement(width: Double(width), height: Double(height)) }.max() ?? 0
            let maxTurn = kept.map { abs($0.transform.degrees) }.max() ?? 0
            line += String(format: " · up to %.1f px, %.2f° · keeps %.1f%%", maxShift, maxTurn, cropFraction * 100)
            return line
        }
    }

    // MARK: - From files

    /// Measures `urls` (any stills the decoders read — DNG, JPEG, HEIC) and
    /// returns where each sits against the sharpest. Planes decode on
    /// `FramingMeasurement.defaultWorkers` threads.
    public static func align(
        urls: [URL],
        configuration: Configuration = Configuration(),
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> Result {
        guard let first = urls.first else { throw LapseError.noInputFrames }
        guard let size = StackFrameDecoder.pixelSize(of: first) else { throw LapseError.imageLoadFailed(first) }
        let longSide = Double(max(size.width, size.height))
        let scale = min(1, Double(configuration.measurementLongSide) / longSide)
        let decoder = FramingLumaDecoder(scale: scale)
        let start = Date()
        let planes = try decodePlanes(urls: urls, decoder: decoder, workers: configuration.workers, progress: progress, isCancelled: isCancelled)
        var result = align(
            planes: planes, names: urls.map(\.lastPathComponent),
            fullWidth: size.width, fullHeight: size.height,
            configuration: configuration)
        result.measureSeconds = Date().timeIntervalSince(start)
        return result
    }

    static func decodePlanes(
        urls: [URL], decoder: FramingLumaDecoder, workers limit: Int?,
        progress: (@Sendable (Double) -> Void)?, isCancelled: (@Sendable () -> Bool)?
    ) throws -> [LumaPlane] {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var planes: [LumaPlane?]
            var failure: Error?
            var done = 0
            init(count: Int) { planes = Array(repeating: nil, count: count) }
        }
        let box = Box(count: urls.count)
        let workers = max(1, min(limit ?? FramingMeasurement.defaultWorkers, urls.count))
        let next = ManagedAtomicCounter()
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                let index = next.increment()
                guard index < urls.count else { return }
                if isCancelled?() == true {
                    box.lock.lock(); box.failure = box.failure ?? CancellationError(); box.lock.unlock()
                    return
                }
                do {
                    let plane = try autoreleasepool { try decoder.luma(at: urls[index]) }
                    box.lock.lock()
                    box.planes[index] = plane
                    box.done += 1
                    let done = box.done
                    box.lock.unlock()
                    progress?(Double(done) / Double(urls.count))
                } catch {
                    box.lock.lock(); box.failure = box.failure ?? error; box.lock.unlock()
                    return
                }
            }
        }
        if let failure = box.failure { throw failure }
        return box.planes.map { $0! }
    }

    // MARK: - The core, on planes

    /// What one frame's registration against the provisional reference found,
    /// before any decision is made about it.
    struct Measurement {
        var registered = false
        var transform = StackTransform.identity
        var model = "similarity"
        var tiles = 0
        var inliers = 0
        var response = 0.0
        var residual = 0.0
        /// Median, over the agreeing (static) tiles, of this frame's tile
        /// sharpness ÷ the provisional reference's — moving subjects can't
        /// sway it. Nil when no tile agreed.
        var staticSharpness: Double?
        /// Grid indices of the tiles that agreed.
        var inlierTiles: [Int] = []
        /// RMS of the agreeing tiles against a projective fit, full-size px.
        var projectiveResidual: Double?
    }

    /// The measurement on already-decoded log-luma planes (`FramingLumaDecoder`
    /// output, or synthetic ones in tests). Planes of a different size from
    /// the reference's are dropped.
    ///
    /// Two passes: every frame registers against a provisional reference (the
    /// sharpest by whole-frame gradient energy); then the true reference is
    /// the frame sharpest on the tiles that agreed — the static scene, so a
    /// train arriving or leaving can't make a frame look sharper or softer —
    /// and every transform is re-expressed against it before anything is
    /// dropped.
    public static func align(
        planes: [LumaPlane], names: [String], fullWidth: Int, fullHeight: Int,
        configuration: Configuration = Configuration()
    ) -> Result {
        precondition(planes.count == names.count && !planes.isEmpty)
        let globalSharpness = planes.map(Self.sharpness(of:))
        let provisional = configuration.referenceIndex.map { min(max($0, 0), planes.count - 1) }
            ?? globalSharpness.indices.max(by: { globalSharpness[$0] < globalSharpness[$1] })!
        let reference = planes[provisional]
        let planeWidth = reference.width
        let planeHeight = reference.height
        let toFullX = Double(fullWidth) / Double(planeWidth)
        let toFullY = Double(fullHeight) / Double(planeHeight)

        // Coarse whole-frame shift on a half-size copy: one candidate for
        // where to cut each frame's tiles (zero is the other).
        let coarseReference = downsample2(reference)
        let coarseReferenceSpectrum = PhaseCorrelator(
            width: coarseReference.width, height: coarseReference.height, highPassRadius: 12
        ).spectrum(of: coarseReference)

        let grid = TileGrid(width: planeWidth, height: planeHeight, configuration: configuration)
        let tileCorrelatorRadius = max(4, grid.tile / 16)
        let referenceTiles: [PhaseCorrelator.Spectrum]
        let referenceTileEnergy: [Double]
        do {
            let correlator = PhaseCorrelator(width: grid.tile, height: grid.tile, highPassRadius: tileCorrelatorRadius)
            let tiles = grid.origins.map { extractTile(reference, x: $0.x, y: $0.y, size: grid.tile) }
            referenceTiles = tiles.map { correlator.spectrum(of: $0) }
            referenceTileEnergy = tiles.map(sharpness(of:))
        }

        final class Slots: @unchecked Sendable {
            let lock = NSLock()
            var measurements: [Measurement?]
            init(count: Int) { measurements = Array(repeating: nil, count: count) }
        }
        let slots = Slots(count: planes.count)
        slots.measurements[provisional] = Measurement(
            registered: true, transform: .identity, model: "reference", tiles: grid.origins.count,
            inliers: grid.origins.count, response: 1, residual: 0, staticSharpness: 1,
            inlierTiles: Array(grid.origins.indices))
        let others = planes.indices.filter { $0 != provisional }
        let next = ManagedAtomicCounter()
        let workers = max(1, min(configuration.workers ?? ProcessInfo.processInfo.activeProcessorCount, others.count, 8))
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            // Each worker owns its correlators (they reuse FFT scratch).
            let coarse = PhaseCorrelator(width: coarseReference.width, height: coarseReference.height, highPassRadius: 12)
            let tileCorrelator = PhaseCorrelator(width: grid.tile, height: grid.tile, highPassRadius: tileCorrelatorRadius)
            while true {
                let slot = next.increment()
                guard slot < others.count else { return }
                let index = others[slot]
                let measurement = measureFrame(
                    plane: planes[index], referenceSize: (planeWidth, planeHeight),
                    coarse: coarse, coarseReference: coarseReferenceSpectrum,
                    tileCorrelator: tileCorrelator, referenceTiles: referenceTiles,
                    referenceTileEnergy: referenceTileEnergy, grid: grid,
                    toFull: (toFullX, toFullY), configuration: configuration)
                slots.lock.lock()
                slots.measurements[index] = measurement
                slots.lock.unlock()
            }
        }
        let measurements = slots.measurements.map { $0! }

        // The true reference: sharpest on the static tiles (unless pinned).
        var referenceIndex = provisional
        if configuration.referenceIndex == nil {
            let candidates = measurements.indices.filter { measurements[$0].registered && measurements[$0].staticSharpness != nil }
            if let best = candidates.max(by: { measurements[$0].staticSharpness! < measurements[$1].staticSharpness! }),
               measurements[best].staticSharpness! > 1.03 {
                referenceIndex = best
            }
        }
        let anchor = measurements[referenceIndex]
        let anchorSharpness = anchor.staticSharpness ?? 1
        let anchorGlobal = max(globalSharpness[referenceIndex], 1e-12)

        var frames: [Frame] = []
        for (index, m) in measurements.enumerated() {
            let relative = m.staticSharpness.map { $0 / anchorSharpness } ?? globalSharpness[index] / anchorGlobal
            var frame = Frame(
                index: index, name: names[index],
                transform: index == referenceIndex ? .identity : m.transform.relative(to: anchor.transform, width: Double(fullWidth), height: Double(fullHeight)),
                sharpness: globalSharpness[index], relativeSharpness: relative,
                tiles: m.tiles, inliers: m.inliers, response: m.response, residual: m.residual,
                kept: false, dropReason: nil,
                model: index == referenceIndex ? "reference" : (index == provisional ? "similarity" : m.model))
            if index == referenceIndex {
                frame.relativeSharpness = 1
                frame.kept = true
            } else if m.model == "different size" {
                frame.dropReason = "different size"
            } else if relative < configuration.minRelativeSharpness {
                frame.dropReason = "motion blur"
            } else if !m.registered {
                frame.dropReason = "no registration"
            } else if abs(frame.transform.degrees) > configuration.maxRotationDegrees
                        || abs(frame.transform.scale - 1) > configuration.maxScaleDeviation {
                frame.dropReason = "moved too far"
            } else {
                frame.kept = true
            }
            frames.append(frame)
        }

        for index in frames.indices where index != referenceIndex {
            frames[index].projectiveResidual = measurements[index].projectiveResidual
        }

        // Static regions: tiles that agreed for this frame and for the
        // reference (both against the provisional), placed in the
        // reference's pixels.
        let referenceTileSet = Set(measurements[referenceIndex].inlierTiles)
        let tileSide = Double(grid.tile) * (toFullX + toFullY) / 2
        for index in frames.indices where index != referenceIndex {
            let shared = measurements[index].inlierTiles.filter { referenceTileSet.contains($0) }
            frames[index].staticRegions = shared.map { tile in
                let origin = grid.origins[tile]
                let centre = CGPoint(
                    x: (Double(origin.x) + Double(grid.tile) / 2) * toFullX,
                    y: (Double(origin.y) + Double(grid.tile) / 2) * toFullY)
                let placed = anchor.transform.framePoint(forReference: centre, width: Double(fullWidth), height: Double(fullHeight))
                return Crop(
                    x: Int((Double(placed.x) - tileSide / 2).rounded()), y: Int((Double(placed.y) - tileSide / 2).rounded()),
                    width: Int(tileSide.rounded()), height: Int(tileSide.rounded()))
            }
        }

        // The crop, and the frames that would cost too much of it.
        var crop = overlapCrop(frames: frames, width: fullWidth, height: fullHeight)
        let fullArea = Double(fullWidth * fullHeight)
        while Double(crop.width * crop.height) / fullArea < configuration.minCropFraction,
              frames.filter(\.kept).count > configuration.minFrames {
            var best: (index: Int, crop: Crop)?
            for candidate in frames.indices where frames[candidate].kept && candidate != referenceIndex {
                var trial = frames
                trial[candidate].kept = false
                let trialCrop = overlapCrop(frames: trial, width: fullWidth, height: fullHeight)
                if best == nil || trialCrop.width * trialCrop.height > best!.crop.width * best!.crop.height {
                    best = (candidate, trialCrop)
                }
            }
            guard let best, best.crop.width * best.crop.height > crop.width * crop.height else { break }
            frames[best.index].kept = false
            frames[best.index].dropReason = "would crop too much"
            crop = best.crop
        }

        return Result(
            referenceIndex: referenceIndex, referenceName: names[referenceIndex],
            width: fullWidth, height: fullHeight, frames: frames, crop: crop,
            cropFraction: Double(crop.width * crop.height) / fullArea,
            measureSeconds: 0, configuration: configuration)
    }

    private static func measureFrame(
        plane: LumaPlane, referenceSize: (Int, Int),
        coarse: PhaseCorrelator, coarseReference: PhaseCorrelator.Spectrum,
        tileCorrelator: PhaseCorrelator, referenceTiles: [PhaseCorrelator.Spectrum],
        referenceTileEnergy: [Double], grid: TileGrid,
        toFull: (x: Double, y: Double), configuration: Configuration
    ) -> Measurement {
        var result = Measurement()
        guard plane.width == referenceSize.0, plane.height == referenceSize.1 else {
            result.model = "different size"
            return result
        }
        let global = coarse.shift(from: coarseReference, to: coarse.spectrum(of: downsample2(plane)))
        let centre = (x: Double(plane.width) / 2, y: Double(plane.height) / 2)
        let half = Double(grid.tile) / 2

        // Tile matches for one cut offset: reference tile centre → where it
        // shows in this frame, with the frame tile's sharpness ratio.
        func matches(offsetX: Int, offsetY: Int) -> (matches: [Match], energy: [Double]) {
            var found: [Match] = []
            var energy: [Double] = []
            for (tileIndex, origin) in grid.origins.enumerated() {
                let fx = min(max(origin.x + offsetX, 0), plane.width - grid.tile)
                let fy = min(max(origin.y + offsetY, 0), plane.height - grid.tile)
                let tile = extractTile(plane, x: fx, y: fy, size: grid.tile)
                let shift = tileCorrelator.shift(from: referenceTiles[tileIndex], to: tileCorrelator.spectrum(of: tile))
                guard shift.response >= configuration.minTileResponse else { continue }
                found.append(Match(
                    px: Double(origin.x) + half, py: Double(origin.y) + half,
                    qx: Double(fx) + half + shift.dx, qy: Double(fy) + half + shift.dy,
                    weight: shift.response, tile: tileIndex))
                energy.append(sharpness(of: tile) / max(referenceTileEnergy[tileIndex], 1e-12))
            }
            return (found, energy)
        }

        // Candidate cuts: the whole-frame shift, and none at all (a big
        // moving subject can win the whole-frame peak; a hand rarely moves
        // further than a tile can reach). The better consensus wins.
        let globalX = Int((global.dx * 2).rounded()), globalY = Int((global.dy * 2).rounded())
        var candidates = [(globalX, globalY)]
        if abs(globalX) > 2 || abs(globalY) > 2 { candidates.append((0, 0)) }
        var best: (matches: [Match], energy: [Double], fit: Similarity?, inliers: [Int], score: Double)?
        for (ox, oy) in candidates {
            let (found, energy) = matches(offsetX: ox, offsetY: oy)
            var fit: Similarity?
            var inliers: [Int] = []
            if found.count >= 2 {
                (fit, inliers) = consensusFit(found, centre: centre, configuration: configuration)
            }
            let score = inliers.reduce(0.0) { $0 + found[$1].weight }
            if best == nil || score > best!.score {
                best = (found, energy, fit, inliers, score)
            }
        }
        guard let chosen = best else { return result }
        result.tiles = chosen.matches.count
        let enoughInliers = chosen.inliers.count >= configuration.minInlierTiles
            && Double(chosen.inliers.count) >= configuration.minInlierFraction * Double(max(chosen.matches.count, 1))
        if let model = chosen.fit, enoughInliers {
            let degrees = atan2(model.b, model.a) * 180 / .pi
            let scale = configuration.allowScale ? hypot(model.a, model.b) : 1
            result.transform = StackTransform(dx: model.tx * toFull.x, dy: model.ty * toFull.y, degrees: degrees, scale: scale)
            result.model = configuration.allowScale ? "similarity" : "rigid"
            result.inliers = chosen.inliers.count
            let responses = chosen.inliers.map { chosen.matches[$0].weight }.sorted()
            result.response = responses[responses.count / 2]
            let squared = chosen.inliers.map { model.residual(chosen.matches[$0], centre: centre) }.map { $0 * $0 }
            result.residual = sqrt(squared.reduce(0, +) / Double(squared.count)) * (toFull.x + toFull.y) / 2
            let ratios = chosen.inliers.map { chosen.energy[$0] }.sorted()
            result.staticSharpness = ratios[ratios.count / 2]
            result.inlierTiles = chosen.inliers.map { chosen.matches[$0].tile }
            let inlierMatches = chosen.inliers.map { chosen.matches[$0] }
            if configuration.projective, inlierMatches.count >= configuration.minProjectiveTiles,
               spans(inlierMatches, width: Double(plane.width), height: Double(plane.height)),
               let h = fitHomography(inlierMatches) {
                let sq = inlierMatches.map { homographyResidual(h, $0) }.map { $0 * $0 }
                let residual = sqrt(sq.reduce(0, +) / Double(sq.count)) * (toFull.x + toFull.y) / 2
                result.projectiveResidual = residual
                // In full-size pixels: diag(1/sx, 1/sy, 1) · H · diag(sx, sy, 1).
                let sx = 1 / toFull.x, sy = 1 / toFull.y
                let full = StackTransform.normalised([
                    h[0], h[1] * sy / sx, h[2] / sx,
                    h[3] * sx / sy, h[4], h[5] / sy,
                    h[6] * sx, h[7] * sy, h[8]])
                var projective = result.transform
                projective.homography = full
                let fullWidth = Double(plane.width) * toFull.x, fullHeight = Double(plane.height) * toFull.y
                let corners = [CGPoint(x: 0, y: 0), CGPoint(x: fullWidth, y: 0), CGPoint(x: fullWidth, y: fullHeight), CGPoint(x: 0, y: fullHeight)]
                let departure = corners.map { corner -> Double in
                    let a = projective.framePoint(forReference: corner, width: fullWidth, height: fullHeight)
                    let b = result.transform.framePoint(forReference: corner, width: fullWidth, height: fullHeight)
                    return hypot(Double(a.x - b.x), Double(a.y - b.y))
                }.max() ?? .infinity
                if residual < result.residual, departure <= configuration.maxProjectiveDeparture * hypot(fullWidth, fullHeight) {
                    result.transform = projective
                    result.residual = residual
                    result.model = "projective"
                }
            }
            result.registered = true
        } else if global.response >= configuration.minGlobalResponse && chosen.matches.count < configuration.minInlierTiles {
            // Too little texture for the tiles to vote, but the whole frame
            // correlates: translation only — honest about what it measured.
            result.transform = StackTransform(dx: global.dx * 2 * toFull.x, dy: global.dy * 2 * toFull.y)
            result.model = "translation"
            result.response = global.response
            result.registered = true
        }
        return result
    }

    // MARK: - Sharpness

    /// Mean squared Laplacian of the plane at half its size over the central
    /// 80% — gradient energy that hand-shake blur takes away. Log-luma
    /// planes make it exposure-invariant (a stop is an offset).
    public static func sharpness(of plane: LumaPlane) -> Double {
        let small = downsample2(plane)
        let w = small.width, h = small.height
        guard w >= 8, h >= 8 else { return 0 }
        let x0 = max(1, w / 10), x1 = min(w - 1, w - w / 10)
        let y0 = max(1, h / 10), y1 = min(h - 1, h - h / 10)
        var total = 0.0
        small.pixels.withUnsafeBufferPointer { p in
            for y in y0..<y1 {
                var row = 0.0
                let base = y * w
                for x in x0..<x1 {
                    let c = p[base + x]
                    let lap = p[base + x - 1] + p[base + x + 1] + p[base + x - w] + p[base + x + w] - 4 * c
                    row += Double(lap * lap)
                }
                total += row
            }
        }
        return total / Double((x1 - x0) * (y1 - y0))
    }

    // MARK: - Tiles

    struct TileGrid {
        let tile: Int
        let origins: [(x: Int, y: Int)]

        init(width: Int, height: Int, configuration: Configuration) {
            let shortSide = min(width, height)
            let tile = configuration.tileSize ?? (shortSide >= 1024 ? 256 : shortSide >= 512 ? 128 : 64)
            self.tile = min(tile, shortSide)
            let across = max(2, min(configuration.maxTilesAcross, Int(Double(width) / Double(self.tile) * 0.8)))
            let down = max(2, min(configuration.maxTilesDown, Int(Double(height) / Double(self.tile) * 0.8)))
            var origins: [(Int, Int)] = []
            for row in 0..<down {
                for column in 0..<across {
                    let fx = across == 1 ? 0.5 : Double(column) / Double(across - 1)
                    let fy = down == 1 ? 0.5 : Double(row) / Double(down - 1)
                    // Centres spread from a tile's half-width (plus a margin
                    // for drift) in from each edge.
                    let marginX = Double(width - self.tile) * 0.04
                    let marginY = Double(height - self.tile) * 0.04
                    let x = Int(marginX + fx * (Double(width - self.tile) - 2 * marginX))
                    let y = Int(marginY + fy * (Double(height - self.tile) - 2 * marginY))
                    origins.append((x, y))
                }
            }
            self.origins = origins
        }
    }

    static func extractTile(_ plane: LumaPlane, x: Int, y: Int, size: Int) -> LumaPlane {
        var pixels = [Float](repeating: 0, count: size * size)
        plane.pixels.withUnsafeBufferPointer { source in
            pixels.withUnsafeMutableBufferPointer { destination in
                for row in 0..<size {
                    let sy = min(max(y + row, 0), plane.height - 1)
                    let sourceRow = source.baseAddress! + sy * plane.width
                    let x0 = min(max(x, 0), plane.width - size)
                    (destination.baseAddress! + row * size).update(from: sourceRow + x0, count: size)
                }
            }
        }
        return LumaPlane(width: size, height: size, pixels: pixels)
    }

    /// 2×2 box average (odd edges dropped).
    static func downsample2(_ plane: LumaPlane) -> LumaPlane {
        let w = plane.width / 2, h = plane.height / 2
        var pixels = [Float](repeating: 0, count: w * h)
        plane.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let r0 = 2 * y * plane.width, r1 = r0 + plane.width
                for x in 0..<w {
                    pixels[y * w + x] = 0.25 * (p[r0 + 2 * x] + p[r0 + 2 * x + 1] + p[r1 + 2 * x] + p[r1 + 2 * x + 1])
                }
            }
        }
        return LumaPlane(width: w, height: h, pixels: pixels)
    }

    // MARK: - Fitting

    struct Match {
        var px, py: Double   // reference point (plane px)
        var qx, qy: Double   // where it shows in the frame
        var weight: Double
        var tile: Int = 0
    }

    /// q − c = A·(p − c) + t with A = [[a, −b], [b, a]].
    struct Similarity {
        var a, b, tx, ty: Double

        func residual(_ m: Match, centre: (x: Double, y: Double)) -> Double {
            let ux = m.px - centre.x, uy = m.py - centre.y
            let ex = a * ux - b * uy + tx - (m.qx - centre.x)
            let ey = b * ux + a * uy + ty - (m.qy - centre.y)
            return hypot(ex, ey)
        }
    }

    /// Weighted least-squares similarity (Umeyama without the reflection
    /// case) through `matches`; `rigid` normalises the scale out.
    static func fitSimilarity(_ matches: [Match], centre: (x: Double, y: Double), rigid: Bool) -> Similarity? {
        var sw = 0.0, mux = 0.0, muy = 0.0, mvx = 0.0, mvy = 0.0
        for m in matches {
            sw += m.weight
            mux += m.weight * (m.px - centre.x); muy += m.weight * (m.py - centre.y)
            mvx += m.weight * (m.qx - centre.x); mvy += m.weight * (m.qy - centre.y)
        }
        guard sw > 0 else { return nil }
        mux /= sw; muy /= sw; mvx /= sw; mvy /= sw
        var suu = 0.0, sa = 0.0, sb = 0.0
        for m in matches {
            let ux = m.px - centre.x - mux, uy = m.py - centre.y - muy
            let vx = m.qx - centre.x - mvx, vy = m.qy - centre.y - mvy
            suu += m.weight * (ux * ux + uy * uy)
            sa += m.weight * (ux * vx + uy * vy)
            sb += m.weight * (ux * vy - uy * vx)
        }
        var a = 1.0, b = 0.0
        if suu > 1e-9 {
            a = sa / suu
            b = sb / suu
        }
        if rigid {
            let norm = hypot(a, b)
            if norm > 1e-9 { a /= norm; b /= norm } else { a = 1; b = 0 }
        }
        let tx = mvx - (a * mux - b * muy)
        let ty = mvy - (b * mux + a * muy)
        return Similarity(a: a, b: b, tx: tx, ty: ty)
    }

    /// A projective transform `q ~ H·p` through `matches` (normalised DLT,
    /// weighted), nil when degenerate. Row-major 3×3, `H[8] = 1`.
    static func fitHomography(_ matches: [Match]) -> [Double]? {
        guard matches.count >= 5 else { return nil }
        // Normalise both point sets (Hartley): centroid to 0, mean distance √2.
        func normaliser(_ points: [(Double, Double)]) -> (Double, Double, Double) {
            let cx = points.map(\.0).reduce(0, +) / Double(points.count)
            let cy = points.map(\.1).reduce(0, +) / Double(points.count)
            let mean = points.map { hypot($0.0 - cx, $0.1 - cy) }.reduce(0, +) / Double(points.count)
            return (cx, cy, mean > 0 ? sqrt(2) / mean : 1)
        }
        let (pcx, pcy, ps) = normaliser(matches.map { ($0.px, $0.py) })
        let (qcx, qcy, qs) = normaliser(matches.map { ($0.qx, $0.qy) })
        // Linear least squares with h8 = 1: 8 unknowns, 2 rows per match.
        var ata = [Double](repeating: 0, count: 64)
        var atb = [Double](repeating: 0, count: 8)
        for m in matches {
            let x = (m.px - pcx) * ps, y = (m.py - pcy) * ps
            let u = (m.qx - qcx) * qs, v = (m.qy - qcy) * qs
            let rows: [([Double], Double)] = [
                ([x, y, 1, 0, 0, 0, -u * x, -u * y], u),
                ([0, 0, 0, x, y, 1, -v * x, -v * y], v),
            ]
            for (a, b) in rows {
                for i in 0..<8 {
                    atb[i] += m.weight * a[i] * b
                    for j in 0..<8 { ata[i * 8 + j] += m.weight * a[i] * a[j] }
                }
            }
        }
        guard let h = solve(ata, atb, n: 8) else { return nil }
        // Undo the normalisation: H = Tq⁻¹ · Hn · Tp.
        let hn = h + [1]
        let tp = [ps, 0, -ps * pcx, 0, ps, -ps * pcy, 0, 0, 1]
        let tqInverse = [1 / qs, 0, qcx, 0, 1 / qs, qcy, 0, 0, 1]
        let full = multiply3(tqInverse, multiply3(hn, tp))
        guard abs(full[8]) > 1e-12 else { return nil }
        return full.map { $0 / full[8] }
    }

    static func multiply3(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { out[i * 3 + j] += a[i * 3 + k] * b[k * 3 + j] } } }
        return out
    }

    /// Gaussian elimination with partial pivoting; nil when singular.
    static func solve(_ matrix: [Double], _ vector: [Double], n: Int) -> [Double]? {
        var a = matrix, b = vector
        for column in 0..<n {
            var pivot = column
            for row in (column + 1)..<n where abs(a[row * n + column]) > abs(a[pivot * n + column]) { pivot = row }
            guard abs(a[pivot * n + column]) > 1e-14 else { return nil }
            if pivot != column {
                for k in 0..<n { a.swapAt(column * n + k, pivot * n + k) }
                b.swapAt(column, pivot)
            }
            for row in (column + 1)..<n {
                let factor = a[row * n + column] / a[column * n + column]
                for k in column..<n { a[row * n + k] -= factor * a[column * n + k] }
                b[row] -= factor * b[column]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row * n + k] * x[k] }
            x[row] = sum / a[row * n + row]
        }
        return x
    }

    /// Whether the matches cover enough of the frame to pin a projective fit:
    /// at least 60 % of its width and height.
    static func spans(_ matches: [Match], width: Double, height: Double) -> Bool {
        let xs = matches.map(\.px), ys = matches.map(\.py)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return false }
        return (x1 - x0) >= 0.6 * width && (y1 - y0) >= 0.6 * height
    }

    static func homographyResidual(_ h: [Double], _ m: Match) -> Double {
        let w = h[6] * m.px + h[7] * m.py + h[8]
        let x = (h[0] * m.px + h[1] * m.py + h[2]) / w
        let y = (h[3] * m.px + h[4] * m.py + h[5]) / w
        return hypot(x - m.qx, y - m.qy)
    }

    /// Exhaustive two-point consensus (every pair of tiles proposes a
    /// transform; the one whose agreeing tiles carry the most correlation
    /// wins), then two weighted refits on the agreeing tiles.
    static func consensusFit(
        _ matches: [Match], centre: (x: Double, y: Double), configuration: Configuration
    ) -> (Similarity?, [Int]) {
        let rigid = !configuration.allowScale
        let tolerance = configuration.inlierTolerance
        func inliers(_ model: Similarity) -> [Int] {
            matches.indices.filter { model.residual(matches[$0], centre: centre) <= tolerance }
        }
        var best: (score: Double, model: Similarity)?
        for i in 0..<matches.count {
            for j in (i + 1)..<matches.count {
                let separation = hypot(matches[i].px - matches[j].px, matches[i].py - matches[j].py)
                guard separation > 1 else { continue }
                var pair = [matches[i], matches[j]]
                pair[0].weight = 1; pair[1].weight = 1
                guard let model = fitSimilarity(pair, centre: centre, rigid: rigid) else { continue }
                let scale = hypot(model.a, model.b)
                guard abs(scale - 1) <= max(configuration.maxScaleDeviation * 2, 0.01) else { continue }
                let score = inliers(model).reduce(0.0) { $0 + matches[$1].weight }
                if best == nil || score > best!.score { best = (score, model) }
            }
        }
        // A single usable tile proposes a pure shift.
        if best == nil, let only = matches.first {
            best = (only.weight, Similarity(a: 1, b: 0, tx: only.qx - only.px, ty: only.qy - only.py))
        }
        guard var model = best?.model else { return (nil, []) }
        var set = inliers(model)
        for _ in 0..<2 {
            guard set.count >= 2, let refit = fitSimilarity(set.map { matches[$0] }, centre: centre, rigid: rigid) else { break }
            model = refit
            set = inliers(model)
        }
        return (model, set)
    }

    // MARK: - Crop

    /// The largest rectangle of the frame's own aspect inside the reference
    /// and every kept frame's footprint, in whole even pixels.
    public static func overlapCrop(frames: [Frame], width: Int, height: Int) -> Crop {
        let w = Double(width), h = Double(height)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        var polygon = corners
        for frame in frames where frame.kept && frame.transform != .identity {
            let footprint = corners.map { frame.transform.referencePoint(forFrame: $0, width: w, height: h) }
            polygon = clip(polygon, by: footprint)
            if polygon.count < 3 { return Crop(x: 0, y: 0, width: 2, height: 2) }
        }
        guard frames.contains(where: { $0.kept && $0.transform != .identity }) else {
            return Crop(x: 0, y: 0, width: width & ~1, height: height & ~1)
        }
        let rect = largestRect(in: polygon, aspect: w / h)
        // Inward to whole pixels, even sizes (the DNG mosaic wants pairs) —
        // with a hair of slack, so the search converging a whisker under a
        // whole pixel doesn't cost one.
        let x0 = Int(ceil(Double(rect.minX) - 1e-3)), y0 = Int(ceil(Double(rect.minY) - 1e-3))
        var x1 = Int(floor(Double(rect.maxX) + 1e-3)), y1 = Int(floor(Double(rect.maxY) + 1e-3))
        x1 = min(x1, width); y1 = min(y1, height)
        let cw = max(2, (x1 - x0) & ~1), ch = max(2, (y1 - y0) & ~1)
        return Crop(x: max(0, x0), y: max(0, y0), width: cw, height: ch)
    }

    /// Sutherland–Hodgman: `subject` clipped by the convex `clipper`
    /// (either winding).
    static func clip(_ subject: [CGPoint], by clipper: [CGPoint]) -> [CGPoint] {
        guard clipper.count >= 3 else { return subject }
        let orientation = signedArea(clipper) >= 0 ? 1.0 : -1.0
        var output = subject
        for i in clipper.indices {
            let a = clipper[i], b = clipper[(i + 1) % clipper.count]
            func inside(_ p: CGPoint) -> Bool {
                orientation * Double((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) >= -1e-9
            }
            func intersection(_ p: CGPoint, _ q: CGPoint) -> CGPoint {
                let denominator = (p.x - q.x) * (a.y - b.y) - (p.y - q.y) * (a.x - b.x)
                guard abs(denominator) > 1e-12 else { return q }
                let t = ((p.x - a.x) * (a.y - b.y) - (p.y - a.y) * (a.x - b.x)) / denominator
                return CGPoint(x: p.x + t * (q.x - p.x), y: p.y + t * (q.y - p.y))
            }
            let input = output
            output = []
            guard !input.isEmpty else { break }
            var previous = input[input.count - 1]
            for current in input {
                if inside(current) {
                    if !inside(previous) { output.append(intersection(previous, current)) }
                    output.append(current)
                } else if inside(previous) {
                    output.append(intersection(previous, current))
                }
                previous = current
            }
        }
        return output
    }

    static func signedArea(_ polygon: [CGPoint]) -> Double {
        var area = 0.0
        for i in polygon.indices {
            let p = polygon[i], q = polygon[(i + 1) % polygon.count]
            area += Double(p.x * q.y - q.x * p.y)
        }
        return area / 2
    }

    static func contains(_ polygon: [CGPoint], _ point: CGPoint) -> Bool {
        let orientation = signedArea(polygon) >= 0 ? 1.0 : -1.0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if orientation * Double((b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)) < -1e-6 { return false }
        }
        return true
    }

    /// Largest axis-aligned rectangle of `aspect` (width ÷ height) inside the
    /// convex `polygon`: a binary search on size for each candidate centre,
    /// on a coarse grid around the centroid and then a finer one around the
    /// best.
    static func largestRect(in polygon: [CGPoint], aspect: Double) -> CGRect {
        guard polygon.count >= 3 else { return .zero }
        let xs = polygon.map { Double($0.x) }, ys = polygon.map { Double($0.y) }
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        func fits(_ cx: Double, _ cy: Double, _ halfW: Double) -> Bool {
            let halfH = halfW / aspect
            return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].allSatisfy { sx, sy in
                contains(polygon, CGPoint(x: cx + sx * halfW, y: cy + sy * halfH))
            }
        }
        func largest(at cx: Double, _ cy: Double) -> Double {
            guard contains(polygon, CGPoint(x: cx, y: cy)) else { return 0 }
            var low = 0.0, high = (maxX - minX) / 2
            for _ in 0..<40 {
                let mid = (low + high) / 2
                if fits(cx, cy, mid) { low = mid } else { high = mid }
            }
            return low
        }
        var centre = (x: xs.reduce(0, +) / Double(xs.count), y: ys.reduce(0, +) / Double(ys.count))
        var best = largest(at: centre.x, centre.y)
        var spanX = (maxX - minX) * 0.1, spanY = (maxY - minY) * 0.1
        for _ in 0..<4 {
            let origin = centre
            for i in -3...3 {
                for j in -3...3 {
                    let cx = origin.x + Double(i) / 3 * spanX
                    let cy = origin.y + Double(j) / 3 * spanY
                    let size = largest(at: cx, cy)
                    if size > best { best = size; centre = (cx, cy) }
                }
            }
            spanX /= 3; spanY /= 3
        }
        let halfH = best / aspect
        return CGRect(x: centre.x - best, y: centre.y - halfH, width: best * 2, height: halfH * 2)
    }
}

/// A tiny lock-protected counter for work-stealing loops.
final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    /// Returns the value before incrementing.
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        let current = value
        value += 1
        return current
    }
}
