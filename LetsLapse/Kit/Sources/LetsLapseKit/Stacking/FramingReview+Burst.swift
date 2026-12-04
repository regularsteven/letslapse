import Foundation

/// A Photo burst's analysis written as a framing review (docs/burst-stacking.md
/// › In the app): the same `source/framing.json`, Stabilise commit and undo
/// as an interval shoot, so the two kinds of shoot share one record of
/// "where every frame sits" and one switch that applies it. A burst's review
/// carries the whole transform per frame (`Offset.transform`) and the shared
/// crop (`burst`); an interval review's offsets are shifts alone.
extension FramingReview {

    /// The review of a burst from its alignment. Frames in `result.frames`
    /// order (capture order).
    public static func make(
        burst result: BurstAlignment.Result,
        captureSpanSeconds: Double? = nil,
        quarterTurns: Int = 0,
        reviewedAt: Date = Date()
    ) -> FramingReview {
        let width = Double(result.width), height = Double(result.height)
        let offsets: [Offset] = result.frames.map { frame in
            var offset = Offset(
                name: frame.name, dx: frame.transform.dx, dy: frame.transform.dy,
                confidence: frame.kept ? min(max(frame.response, 0), 1) : 0)
            offset.transform = frame.transform
            offset.dropReason = frame.kept ? nil : (frame.dropReason ?? "dropped")
            offset.relativeSharpness = frame.relativeSharpness
            offset.staticRegions = frame.staticRegions.isEmpty ? nil : frame.staticRegions
            return offset
        }
        let kept = result.kept
        let maxShift = kept.map { $0.transform.maxCornerDisplacement(width: width, height: height) }.max() ?? 0
        let maxDegrees = kept.map { abs($0.transform.degrees) }.max() ?? 0
        let insetX = (width - Double(result.crop.width)) / 2
        let insetY = (height - Double(result.crop.height)) / 2
        let cropFraction = width > 0 && height > 0 ? max(2 * insetX / width, 2 * insetY / height) : 0

        let verdict: Verdict
        if kept.count < 2 {
            verdict = .inconclusive
        } else if maxShift <= 1 {
            verdict = .steady
        } else {
            verdict = .recommended
        }
        let n = result.frames.count
        let dropped = result.dropped
        var parts: [String] = []
        switch verdict {
        case .inconclusive:
            parts.append(kept.count < 2
                ? "Fewer than two frames could be matched — nothing to stack."
                : "The frames could not be matched confidently.")
        case .steady:
            parts.append("All \(kept.count) frames sit within \(format(maxShift)) px of each other — already steady.")
        case .recommended:
            parts.append("The frames moved up to \(format(maxShift)) px and turned up to \(String(format: "%.2f", maxDegrees))°.")
            parts.append("Stabilising lines them up on frame \(displayNumber(name: result.referenceName, index: result.referenceIndex)), the sharpest, and keeps \(String(format: "%.0f", result.cropFraction * 100))% of the picture.")
        }
        if !dropped.isEmpty {
            let reasons = Dictionary(grouping: dropped, by: { $0.dropReason ?? "dropped" })
                .map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
            parts.append("\(dropped.count) of \(n) frame\(dropped.count == 1 ? "" : "s") left out (\(reasons)).")
        }
        let planSummary = "Line every frame up on the sharpest — shift, turn and scale — and keep the part all of them show. The frames stay untouched; the result is applied whenever the frames are stacked."
        var review = FramingReview(
            version: 2, reviewedAt: reviewedAt, width: result.width, height: result.height,
            measurementScale: 1, captureSpanSeconds: captureSpanSeconds,
            frames: offsets, events: [], driftX: 0, driftY: 0,
            verdict: verdict, summary: parts.joined(separator: " "),
            plan: Plan(mode: .lockEverything, referenceX: 0, referenceY: 0,
                       insetX: insetX, insetY: insetY, cropFraction: cropFraction, summary: planSummary),
            stabilisation: nil,
            quarterTurns: QuarterTurns.normalized(quarterTurns) == 0 ? nil : QuarterTurns.normalized(quarterTurns))
        review.burst = BurstReview(
            referenceIndex: result.referenceIndex, referenceName: result.referenceName, crop: result.crop,
            keptArea: result.cropFraction, maxShiftPixels: maxShift, maxDegrees: maxDegrees,
            keptFrames: kept.count, measureSeconds: result.measureSeconds)
        return review
    }

    /// The alignment this burst review records, for the stackers — in the
    /// order of `names` (capture order of the files to stack). nil when this
    /// is not a burst review, or a name is missing from it.
    public func burstAlignment(forNames names: [String]) -> BurstAlignment.Result? {
        guard let burst else { return nil }
        var frames: [BurstAlignment.Frame] = []
        var referenceIndex: Int?
        for (index, name) in names.enumerated() {
            guard let offset = offset(named: name), let transform = offset.transform else { return nil }
            if name == burst.referenceName { referenceIndex = index }
            var frame = BurstAlignment.Frame(
                index: index, name: name, transform: transform,
                sharpness: 0, relativeSharpness: offset.relativeSharpness ?? 1,
                tiles: 0, inliers: 0, response: offset.confidence, residual: 0,
                kept: offset.dropReason == nil, dropReason: offset.dropReason,
                model: name == burst.referenceName ? "reference" : (transform.homography == nil ? "similarity" : "projective"))
            frame.staticRegions = offset.staticRegions ?? []
            frames.append(frame)
        }
        guard let referenceIndex else { return nil }
        return BurstAlignment.Result(
            referenceIndex: referenceIndex, referenceName: burst.referenceName,
            width: width, height: height, frames: frames, crop: burst.crop,
            cropFraction: burst.keptArea, measureSeconds: 0, configuration: BurstAlignment.Configuration())
    }
}
