import Foundation
import Accelerate

/// How a stack's aligned frames become one picture (docs/burst-stacking.md).
public enum StackMethod: String, Codable, CaseIterable, Sendable {
    /// Plain average — the long exposure.
    case mean
    /// Plain sum, no division — the brightening experiment.
    case sum
    /// Per-channel median.
    case median
    /// The denoise blend: a robust mean taken per spatial frequency
    /// (`FrequencyMerge`) — each frame's components pulled toward the
    /// reference's wherever they differ by more than the burst's own noise,
    /// so noise averages away where frames agree while detail the softer
    /// frames lack, and anything that moved, comes from the reference.
    case robustMean
    /// The same idea per pixel: reference-anchored sigma-clipped mean. Each
    /// frame joins the reference only where its local (box-pooled)
    /// difference from the reference is within the noise. Softens the
    /// reference's edges when the other frames are softer than it.
    case sigmaClippedMean
    /// Median, then the mean of the frames that agree with it — crowd
    /// removal: the background most frames show, with their noise averaged.
    case medianClippedMean
}

/// The burst's own noise, measured from the frames: σ of a difference (or a
/// deviation) as a function of signal level, per channel, in half-stop bins
/// of linear value. Read from a low quantile, so moving content — even a
/// majority of it — does not inflate it.
public struct StackNoiseModel: Codable, Equatable, Sendable {
    public static let minLog2: Float = -18
    public static let binWidth: Float = 0.5
    public static let binCount = 48
    /// [channel][bin] σ.
    public var sigma: [[Float]]
    /// One code step of the source's encoding (1/255 for 8-bit JPEGs, 0 for
    /// raw): σ never falls below what that step is worth in linear light at
    /// the level. Without it, a dark 8-bit scene measured σ under one code
    /// (most deviations are exactly zero once quantised) and every 1-code
    /// difference read as disagreement — 80–94 % of a night street called
    /// "contested" (2026-11-21).
    public var encodedStep: Float = 0

    public init(sigma: [[Float]], encodedStep: Float = 0) {
        self.sigma = sigma
        self.encodedStep = encodedStep
    }

    @inline(__always)
    public func sigma(channel: Int, value: Float) -> Float {
        let position = (log2(max(value, 1e-7)) - Self.minLog2) / Self.binWidth
        let clamped = min(max(position - 0.5, 0), Float(Self.binCount - 1))
        let lower = Int(clamped)
        let upper = min(lower + 1, Self.binCount - 1)
        let t = clamped - Float(lower)
        let table = sigma[channel]
        let measured = max(table[lower] * (1 - t) + table[upper] * t, 1e-7)
        guard encodedStep > 0 else { return measured }
        let encoded = StackOutput.srgbEncode(value)
        let step = Self.srgbDecode(encoded + encodedStep) - Self.srgbDecode(encoded)
        return max(measured, step)
    }

    @inline(__always)
    static func srgbDecode(_ encoded: Float) -> Float {
        let v = max(encoded, 0)
        return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func bin(of value: Float) -> Int {
        let position = (log2(max(value, 1e-7)) - minLog2) / binWidth
        return min(max(Int(position), 0), binCount - 1)
    }

    /// Which quantile of |deviation| σ is read from. Not the median: a
    /// train crossing half the frame makes the moving samples a majority in
    /// some brightness bins (measured 2026-11-21 on a 20-frame metro burst:
    /// the median put σ at 10–40× the real noise and let the train ghost
    /// back in). The 20th percentile holds while up to 80% of a bin moves.
    static let quantile = 0.2
    /// |N(0, σ)|'s 20th percentile is 0.2533·σ.
    static let quantileToSigma: Float = 1 / 0.2533471

    /// From per-frame, per-bin samples of |deviation| ([frame][channel][bin]):
    /// each frame's σ from the low quantile of its own samples × `factor`,
    /// then per bin the lower quartile across frames. Per frame first, because
    /// the noise is shared and a frame that doesn't match (a different
    /// exposure, the light changed) has a wider spread of its own: pooled,
    /// those frames inflated σ until the test let them in (2026-11-21 metro
    /// burst). Empty bins are filled from their neighbours.
    static func fit(
        perFrame: [[[[Float]]]], factor: Float, quantile: Double = StackNoiseModel.quantile,
        acrossFrames: Double = 0.25, encodedStep: Float = 0
    ) -> StackNoiseModel {
        // |N(0, σ)|'s q-quantile is σ·√2·erf⁻¹(q).
        let toSigma: Float = quantile == Self.quantile ? quantileToSigma : Float(1 / (sqrt(2) * Self.inverseErf(quantile)))
        var sigma: [[Float]] = []
        for channel in 0..<3 {
            var table = [Float?](repeating: nil, count: binCount)
            for bin in 0..<binCount {
                var perFrameSigma: [Float] = []
                for frame in perFrame where frame[channel][bin].count >= 40 {
                    var values = frame[channel][bin]
                    values.sort()
                    perFrameSigma.append(toSigma * values[Int(Double(values.count) * quantile)] * factor)
                }
                guard !perFrameSigma.isEmpty else { continue }
                perFrameSigma.sort()
                table[bin] = perFrameSigma[Int(Double(perFrameSigma.count - 1) * acrossFrames)]
            }
            // Fill gaps: linear between known bins, nearest beyond the ends.
            let known = table.indices.filter { table[$0] != nil }
            var filled = [Float](repeating: 1e-4, count: binCount)
            if !known.isEmpty {
                for bin in 0..<binCount {
                    if let value = table[bin] { filled[bin] = value; continue }
                    let below = known.last(where: { $0 < bin })
                    let above = known.first(where: { $0 > bin })
                    switch (below, above) {
                    case let (b?, a?):
                        let t = Float(bin - b) / Float(a - b)
                        filled[bin] = table[b]! * (1 - t) + table[a]! * t
                    case let (b?, nil): filled[bin] = table[b]!
                    case let (nil, a?): filled[bin] = table[a]!
                    default: break
                    }
                }
            }
            sigma.append(filled.map { max($0, 1e-7) })
        }
        return StackNoiseModel(sigma: sigma, encodedStep: encodedStep)
    }

    /// erf⁻¹ by Newton on erf (enough for choosing a quantile).
    static func inverseErf(_ y: Double) -> Double {
        var x = 0.0
        for _ in 0..<50 {
            let error = erf(x) - y
            x -= error / (2 / sqrt(Double.pi) * exp(-x * x))
            if abs(error) < 1e-12 { break }
        }
        return x
    }
}


/// How one frame's exposure and colour map onto the reference's: a gain per
/// channel. Per channel, not one for luminance: a burst on auto white
/// balance shifts colour as well as level — on the 2026-11-21 metro burst
/// the train's arrival moved both, and a luminance-only match left the
/// stack 4 % redder and less blue than its reference in the wall.
public struct ExposureMatch: Codable, Equatable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float

    public init(red: Float, green: Float, blue: Float) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let identity = ExposureMatch(red: 1, green: 1, blue: 1)

    public var isIdentity: Bool { red == 1 && green == 1 && blue == 1 }

    /// The green gain — one number for logs.
    public var midGain: Double { Double(green) }
}

public struct StackCombineConfiguration: Codable, Equatable, Sendable {
    public var method: StackMethod
    /// Scale each frame to the reference's exposure first (a burst on auto
    /// exposure, an interval shoot under moving light). Off for `.sum`.
    public var normaliseExposure: Bool = true
    /// Robust mean: a frame counts fully below `rejectStart` σ of local
    /// difference and not at all beyond `rejectFull` σ.
    public var rejectStart: Double = 2.5
    public var rejectFull: Double = 4.0
    /// Robust mean: the difference is judged over a (2r+1)² box, so the test
    /// sees structure rather than single noisy pixels.
    public var poolRadius: Int = 2
    /// Robust mean: the frequency merge's tile and strength.
    public var frequency = FrequencyMerge.Configuration()
    /// Median-clipped mean: a frame agrees with the median within this many σ.
    public var agreementSigma: Double = 3.0
    /// A pixel is "contested" when fewer than this share of frames agree with
    /// its median — where a lingering subject or moving light may remain.
    public var contestedAgreement: Double = 0.7

    public init(method: StackMethod) {
        self.method = method
        if method == .sum || method == .mean { normaliseExposure = false }
    }
}

/// The combined picture plus what the combine saw.
public struct StackResult {
    public var width: Int
    public var height: Int
    /// Interleaved RGB Float32, linear, `colorSpace`.
    public var rgb: [Float]
    public var colorSpace: StackColorSpace
    public var method: StackMethod
    public var frameCount: Int
    /// Each frame's green gain (for logs), and its per-channel match.
    public var gains: [Double]
    public var matches: [ExposureMatch] = []
    public var noise: StackNoiseModel?
    public var diagnostics: StackDiagnostics
    /// Median-clipped mean: per pixel, the share of frames that agreed with
    /// the median, 0…255.
    public var agreement: [UInt8]?
}

public struct StackDiagnostics: Codable, Equatable, Sendable {
    /// Robust mean: share of (pixel, frame) samples left out, 0…1.
    public var rejectedShare: Double = 0
    /// Robust mean: share of pixels that came from the reference alone
    /// (under 1.5 frames' worth averaged) — where something moved.
    public var referenceOnlyShare: Double = 0
    /// Robust mean: how many frames' worth were averaged (the reference
    /// counts 1) — per tile, the one frame's noise variance ÷ the output's,
    /// from the merge weights; the median over the picture. Noise falls by
    /// √ of it in the static scene.
    public var medianFramesUsed: Double = 1
    /// Robust mean: per frame, the share of its pixels that were used.
    public var frameUse: [Double] = []
    /// Median-clipped mean: share of pixels with too little agreement.
    public var contestedShare: Double = 0
    /// Median-clipped mean: mean agreement over the frame, 0…1.
    public var meanAgreement: Double = 1
    public var combineSeconds: Double = 0

    public init() {}
}

public enum StackCombiner {

    public static func combine(
        _ store: AlignedFrameStore,
        configuration: StackCombineConfiguration,
        progress: (@Sendable (Double) -> Void)? = nil
    ) -> StackResult {
        let start = Date()
        let gains = configuration.normaliseExposure ? exposureMatches(store) : Array(repeating: ExposureMatch.identity, count: store.count)
        var noise: StackNoiseModel?
        var result: StackResult
        switch configuration.method {
        case .mean, .sum:
            result = plain(store, gains: gains, divide: configuration.method == .mean, progress: progress)
        case .median:
            result = medianFamily(store, gains: gains, configuration: configuration, clipped: false, noise: nil, progress: progress)
        case .robustMean:
            let model = FrequencyMerge.estimateDifferenceNoise(store, matches: gains)
            noise = model
            result = FrequencyMerge.merge(store, matches: gains, noise: model, configuration: configuration.frequency, progress: progress)
        case .sigmaClippedMean:
            let model = estimateDifferenceNoise(store, gains: gains, radius: configuration.poolRadius)
            noise = model
            result = robustMean(store, gains: gains, noise: model, configuration: configuration, progress: progress)
        case .medianClippedMean:
            let model = estimateMedianNoise(store, gains: gains)
            noise = model
            result = medianFamily(store, gains: gains, configuration: configuration, clipped: true, noise: model, progress: progress)
        }
        result.noise = noise
        result.matches = gains
        result.gains = gains.map(\.midGain)
        result.diagnostics.combineSeconds = Date().timeIntervalSince(start)
        return result
    }

    // MARK: - Bands

    static let bandRows = 32

    static func bands(_ height: Int) -> [(Int, Int)] {
        stride(from: 0, to: height, by: bandRows).map { ($0, min(height, $0 + bandRows)) }
    }

    /// Rows `[y0 − apron, y1 + apron)` of a frame, edge rows replicated,
    /// brought to the reference's exposure by `curve`.
    static func readPadded(_ store: AlignedFrameStore, slot: Int, y0: Int, y1: Int, apron: Int, match curve: ExposureMatch) -> [Float] {
        let rowLength = store.width * 3
        let rows = y1 - y0 + 2 * apron
        var out = [Float](repeating: 0, count: rows * rowLength)
        let lo = max(0, y0 - apron), hi = min(store.height, y1 + apron)
        out.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            store.readRows(slot: slot, y0: lo, rows: hi - lo, into: base + (lo - (y0 - apron)) * rowLength)
            // Replicate the edge rows into the apron.
            for r in 0..<rows {
                let sourceY = y0 - apron + r
                if sourceY < lo {
                    (base + r * rowLength).update(from: base + (lo - (y0 - apron)) * rowLength, count: rowLength)
                } else if sourceY >= hi {
                    (base + r * rowLength).update(from: base + (hi - 1 - (y0 - apron)) * rowLength, count: rowLength)
                }
            }
            if !curve.isIdentity {
                for p in 0..<(rows * store.width) {
                    let i = p * 3
                    base[i] *= curve.red; base[i + 1] *= curve.green; base[i + 2] *= curve.blue
                }
            }
        }
        return out
    }

    /// Box mean of radius `r` over interleaved RGB rows, returning the
    /// `rows − 2r` inner rows (edge-clamped horizontally).
    static func box(_ data: [Float], width: Int, rows: Int, radius r: Int) -> [Float] {
        guard r > 0 else { return data }
        let rowLength = width * 3
        var horizontal = [Float](repeating: 0, count: data.count)
        let norm = 1 / Float((2 * r + 1) * (2 * r + 1))
        data.withUnsafeBufferPointer { src in
            horizontal.withUnsafeMutableBufferPointer { dst in
                for y in 0..<rows {
                    let row = src.baseAddress! + y * rowLength
                    let out = dst.baseAddress! + y * rowLength
                    for c in 0..<3 {
                        var sum: Float = 0
                        for k in -r...r { sum += row[min(max(k, 0), width - 1) * 3 + c] }
                        for x in 0..<width {
                            out[x * 3 + c] = sum
                            let add = min(x + r + 1, width - 1), drop = max(x - r, 0)
                            sum += row[add * 3 + c] - row[drop * 3 + c]
                        }
                    }
                }
            }
        }
        let innerRows = rows - 2 * r
        var result = [Float](repeating: 0, count: innerRows * rowLength)
        horizontal.withUnsafeBufferPointer { src in
            result.withUnsafeMutableBufferPointer { dst in
                for y in 0..<innerRows {
                    let out = dst.baseAddress! + y * rowLength
                    for k in 0...(2 * r) {
                        vDSP_vadd(out, 1, src.baseAddress! + (y + k) * rowLength, 1, out, 1, vDSP_Length(rowLength))
                    }
                    var n = norm
                    vDSP_vsmul(out, 1, &n, out, 1, vDSP_Length(rowLength))
                }
            }
        }
        return result
    }

    // MARK: - Exposure

    /// Per frame, the gains that bring it to the reference's exposure and
    /// colour (`ExposureMatch`): for each channel, the peak of the
    /// distribution of reference ÷ frame, sampled only where the alignment
    /// saw this frame and the reference both show the static scene. The
    /// peak, not the median, and the static tiles, not the frame: on the
    /// 2026-11-21 metro burst the train covered half the frame and a
    /// whole-frame median came out 10 % off and hazed the stack.
    ///
    /// Gains only — no curve. A rendered frame's tone curve can make an
    /// exposure step level-dependent, and that burst's train frames matched
    /// no curve either (the arrival moved the auto exposure *and* the light
    /// on the platform): the honest answer for such a frame is that it
    /// doesn't match, which the noise test then rejects, rather than a curve
    /// fitted to make it look as if it did.
    public static func exposureMatches(_ store: AlignedFrameStore) -> [ExposureMatch] {
        let stepRows = max(1, store.height / 160)
        let rows = Array(stride(from: 0, to: store.height, by: stepRows))
        let stepX = max(1, store.width / 800)
        func samples(_ slot: Int) -> [SIMD3<Float>] {
            var values: [SIMD3<Float>] = []
            var row = [Float](repeating: 0, count: store.width * 3)
            for y in rows {
                row.withUnsafeMutableBufferPointer { store.readRows(slot: slot, y0: y, rows: 1, into: $0.baseAddress!) }
                for x in stride(from: 0, to: store.width, by: stepX) {
                    values.append(SIMD3(row[x * 3], row[x * 3 + 1], row[x * 3 + 2]))
                }
            }
            return values
        }
        let grid = rows.flatMap { y in stride(from: 0, to: store.width, by: stepX).map { (x: $0, y: y) } }
        let reference = samples(store.referenceSlot)
        // Per channel, the mid-tone band of the reference (no black, no clip).
        var bands: [(Float, Float)] = []
        for c in 0..<3 {
            let sorted = reference.map { $0[c] }.filter { $0 > 1e-6 }.sorted()
            guard sorted.count > 100 else { return Array(repeating: .identity, count: store.count) }
            bands.append((sorted[sorted.count / 20], sorted[sorted.count * 98 / 100]))
        }
        return (0..<store.count).map { slot in
            if slot == store.referenceSlot { return .identity }
            var mask = grid.map { store.isStatic(slot: slot, x: $0.x, y: $0.y) }
            if mask.filter({ $0 }).count < 400 { mask = Array(repeating: true, count: grid.count) }
            let values = samples(slot)
            var gains: [Float] = []
            for c in 0..<3 {
                var ratios: [Double] = []
                for i in reference.indices where mask[i] {
                    let r = reference[i][c], f = values[i][c]
                    if r > bands[c].0 && r < bands[c].1 && f > 1e-6 { ratios.append(log(Double(r / f))) }
                }
                gains.append(ratios.count > 50 ? Float(exp(histogramPeak(ratios, range: -2...2, bins: 800))) : 1)
            }
            return ExposureMatch(red: gains[0], green: gains[1], blue: gains[2])
        }
    }

    /// The mode of `values` inside `range`: a histogram smoothed by a small
    /// Gaussian, its highest bin refined by a parabola.
    static func histogramPeak(_ values: [Double], range: ClosedRange<Double>, bins: Int) -> Double {
        var histogram = [Double](repeating: 0, count: bins)
        let width = (range.upperBound - range.lowerBound) / Double(bins)
        for value in values where range.contains(value) {
            histogram[min(bins - 1, Int((value - range.lowerBound) / width))] += 1
        }
        let kernel = (-6...6).map { exp(-Double($0 * $0) / (2 * 2.5 * 2.5)) }
        var smooth = [Double](repeating: 0, count: bins)
        for i in 0..<bins {
            var sum = 0.0
            for (k, weight) in kernel.enumerated() {
                let j = i + k - 6
                if j >= 0 && j < bins { sum += weight * histogram[j] }
            }
            smooth[i] = sum
        }
        guard let peak = smooth.indices.max(by: { smooth[$0] < smooth[$1] }), smooth[peak] > 0 else {
            return 0
        }
        var offset = 0.0
        if peak > 0 && peak < bins - 1 {
            offset = PhaseCorrelator.parabolicOffset(left: smooth[peak - 1], centre: smooth[peak], right: smooth[peak + 1])
        }
        return range.lowerBound + (Double(peak) + 0.5 + offset) * width
    }

    // MARK: - Mean and sum

    static func plain(_ store: AlignedFrameStore, gains: [ExposureMatch], divide: Bool, progress: (@Sendable (Double) -> Void)?) -> StackResult {
        let rowLength = store.width * 3
        var output = [Float](repeating: 0, count: store.height * rowLength)
        let bandList = bands(store.height)
        let done = ManagedAtomicCounter()
        output.withUnsafeMutableBufferPointer { out in
            let base = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: bandList.count) { index in
                let (y0, y1) = bandList[index]
                let count = (y1 - y0) * rowLength
                let target = base + y0 * rowLength
                do {
                    for slot in 0..<store.count {
                        let frame = readPadded(store, slot: slot, y0: y0, y1: y1, apron: 0, match: gains[slot])
                        vDSP_vadd(frame, 1, target, 1, target, 1, vDSP_Length(count))
                    }
                }
                if divide {
                    var n = 1 / Float(store.count)
                    vDSP_vsmul(target, 1, &n, target, 1, vDSP_Length(count))
                }
                progress?(Double(done.increment() + 1) / Double(bandList.count))
            }
        }
        return StackResult(
            width: store.width, height: store.height, rgb: output, colorSpace: store.colorSpace,
            method: divide ? .mean : .sum, frameCount: store.count, gains: gains.map(\.midGain), noise: nil,
            diagnostics: StackDiagnostics(), agreement: nil)
    }

    // MARK: - Robust mean

    /// σ of the box-pooled difference (frame − reference) against the pooled
    /// reference level, per frame, from a sample of bands and only where the
    /// alignment saw the static scene.
    static func estimateDifferenceNoise(_ store: AlignedFrameStore, gains: [ExposureMatch], radius: Int) -> StackNoiseModel {
        let empty = [[Float]](repeating: [], count: StackNoiseModel.binCount)
        var samples = [[[[Float]]]](repeating: [empty, empty, empty], count: store.count)
        let cap = 800
        let bandList = bands(store.height)
        let pick = Swift.stride(from: bandList.count / 24, to: bandList.count, by: max(1, bandList.count / 16)).map { bandList[$0] }
        let rowLength = store.width * 3
        let stepX = max(1, store.width / 400)
        for (y0, y1) in pick {
            let reference = readPadded(store, slot: store.referenceSlot, y0: y0, y1: y1, apron: radius, match: .identity)
            let referenceBox = box(reference, width: store.width, rows: y1 - y0 + 2 * radius, radius: radius)
            for slot in 0..<store.count where slot != store.referenceSlot {
                var frame = readPadded(store, slot: slot, y0: y0, y1: y1, apron: radius, match: gains[slot])
                vDSP_vsub(reference, 1, frame, 1, &frame, 1, vDSP_Length(frame.count))
                let pooled = box(frame, width: store.width, rows: y1 - y0 + 2 * radius, radius: radius)
                for y in stride(from: 0, to: y1 - y0, by: 2) {
                    for x in stride(from: (y / 2) % stepX, to: store.width, by: stepX) where store.isStatic(slot: slot, x: x, y: y0 + y) {
                        for c in 0..<3 {
                            let i = y * rowLength + x * 3 + c
                            let bin = StackNoiseModel.bin(of: referenceBox[i])
                            if samples[slot][c][bin].count < cap { samples[slot][c][bin].append(abs(pooled[i])) }
                        }
                    }
                }
            }
        }
        return StackNoiseModel.fit(perFrame: samples, factor: 1, encodedStep: store.isRaw ? 0 : 1 / 255)
    }

    static func robustMean(
        _ store: AlignedFrameStore, gains: [ExposureMatch], noise: StackNoiseModel,
        configuration: StackCombineConfiguration, progress: (@Sendable (Double) -> Void)?
    ) -> StackResult {
        let width = store.width
        let rowLength = width * 3
        let r = max(0, configuration.poolRadius)
        let apron = r + 1
        let k1 = Float(configuration.rejectStart), k2 = Float(configuration.rejectFull)
        var output = [Float](repeating: 0, count: store.height * rowLength)
        let bandList = bands(store.height)
        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var rejected = 0.0
            var referenceOnly = 0
            var frameUse: [Double]
            /// Frames-used histogram in quarter-frame bins.
            var used: [Int]
            init(frames: Int) {
                frameUse = Array(repeating: 0, count: frames)
                used = Array(repeating: 0, count: frames * 4 + 1)
            }
        }
        let tally = Tally(frames: store.count)
        let done = ManagedAtomicCounter()
        output.withUnsafeMutableBufferPointer { out in
            let base = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: bandList.count) { index in
                let (y0, y1) = bandList[index]
                let rows = y1 - y0
                let paddedRows = rows + 2 * apron
                let reference = readPadded(store, slot: store.referenceSlot, y0: y0, y1: y1, apron: apron, match: .identity)
                // Pooled reference over rows [y0 − 1, y1 + 1): the level σ is read at.
                let referenceBox = box(reference, width: width, rows: paddedRows, radius: r)
                let weightRows = rows + 2
                // σ per pixel and channel for the weight rows.
                var sigma = [Float](repeating: 0, count: weightRows * rowLength)
                for i in 0..<sigma.count { sigma[i] = noise.sigma(channel: i % 3, value: referenceBox[i]) }
                var accumulator = [Float](repeating: 0, count: rows * rowLength)
                var weightSum = [Float](repeating: 1, count: rows * width)
                                // Start from the reference itself.
                for y in 0..<rows {
                    for i in 0..<rowLength { accumulator[y * rowLength + i] = reference[(y + apron) * rowLength + i] }
                }
                var rejected = 0.0
                var frameUse = [Double](repeating: 0, count: store.count)
                var weights = [Float](repeating: 0, count: weightRows * width)
                for slot in 0..<store.count where slot != store.referenceSlot {
                    let frame = readPadded(store, slot: slot, y0: y0, y1: y1, apron: apron, match: gains[slot])
                    var difference = frame
                    vDSP_vsub(reference, 1, frame, 1, &difference, 1, vDSP_Length(frame.count))
                    let pooled = box(difference, width: width, rows: paddedRows, radius: r)
                    // Soft weight from the worst channel's z-score.
                    for y in 0..<weightRows {
                        for x in 0..<width {
                            let i = y * rowLength + x * 3
                            let z = max(abs(pooled[i]) / sigma[i], abs(pooled[i + 1]) / sigma[i + 1], abs(pooled[i + 2]) / sigma[i + 2])
                            weights[y * width + x] = min(max((k2 - z) / (k2 - k1), 0), 1)
                        }
                    }
                    // Erode: a pixel trusts the frame only as much as its
                    // least-trusted neighbour, so rejection covers the edge
                    // of whatever moved.
                    for y in 0..<rows {
                        for x in 0..<width {
                            var w: Float = 1
                            for dy in 0...2 {
                                let row = (y + dy) * width
                                w = min(w, weights[row + max(x - 1, 0)], weights[row + x], weights[row + min(x + 1, width - 1)])
                            }
                            let p = y * width + x
                            weightSum[p] += w
                            rejected += Double(1 - w)
                            frameUse[slot] += Double(w)
                            let i = y * rowLength + x * 3
                            let s = (y + apron) * rowLength + x * 3
                            accumulator[i] += w * frame[s]
                            accumulator[i + 1] += w * frame[s + 1]
                            accumulator[i + 2] += w * frame[s + 2]
                        }
                    }
                }
                let target = base + y0 * rowLength
                var referenceOnly = 0
                var used = [Int](repeating: 0, count: store.count * 4 + 1)
                for p in 0..<(rows * width) {
                    let inverse = 1 / weightSum[p]
                    target[p * 3] = accumulator[p * 3] * inverse
                    target[p * 3 + 1] = accumulator[p * 3 + 1] * inverse
                    target[p * 3 + 2] = accumulator[p * 3 + 2] * inverse
                    if weightSum[p] < 1.5 { referenceOnly += 1 }
                    used[min(used.count - 1, Int(weightSum[p] * 4))] += 1
                }
                frameUse[store.referenceSlot] = Double(rows * width)
                tally.lock.lock()
                tally.rejected += rejected
                tally.referenceOnly += referenceOnly
                for i in 0..<store.count { tally.frameUse[i] += frameUse[i] }
                for i in used.indices { tally.used[i] += used[i] }
                tally.lock.unlock()
                progress?(Double(done.increment() + 1) / Double(bandList.count))
            }
        }
        var diagnostics = StackDiagnostics()
        let pixels = Double(store.width * store.height)
        diagnostics.rejectedShare = store.count > 1 ? tally.rejected / (pixels * Double(store.count - 1)) : 0
        diagnostics.referenceOnlyShare = Double(tally.referenceOnly) / pixels
        diagnostics.frameUse = tally.frameUse.map { $0 / pixels }
        var running = 0
        for (bin, count) in tally.used.enumerated() {
            running += count
            if Double(running) >= pixels / 2 { diagnostics.medianFramesUsed = Double(bin) / 4 + 0.125; break }
        }
        return StackResult(
            width: store.width, height: store.height, rgb: output, colorSpace: store.colorSpace,
            method: .sigmaClippedMean, frameCount: store.count, gains: gains.map(\.midGain), noise: noise,
            diagnostics: diagnostics, agreement: nil)
    }

    // MARK: - Median and median-clipped mean

    /// σ of a frame's deviation from the per-pixel median, against the
    /// median, per frame, where the alignment saw the static scene.
    static func estimateMedianNoise(_ store: AlignedFrameStore, gains: [ExposureMatch]) -> StackNoiseModel {
        let empty = [[Float]](repeating: [], count: StackNoiseModel.binCount)
        var samples = [[[[Float]]]](repeating: [empty, empty, empty], count: store.count)
        let cap = 800
        let n = store.count
        let bandList = bands(store.height)
        let pick = Swift.stride(from: bandList.count / 24, to: bandList.count, by: max(1, bandList.count / 16)).map { bandList[$0] }
        let rowLength = store.width * 3
        let stepX = max(1, store.width / 400)
        var values = [Float](repeating: 0, count: n)
        for (y0, y1) in pick {
            let frames = (0..<n).map { readPadded(store, slot: $0, y0: y0, y1: y1, apron: 0, match: gains[$0]) }
            for y in stride(from: 0, to: y1 - y0, by: 2) {
                for x in stride(from: (y / 2) % stepX, to: store.width, by: stepX) {
                    for c in 0..<3 {
                        let i = y * rowLength + x * 3 + c
                        for f in 0..<n { values[f] = frames[f][i] }
                        let m = median(&values)
                        let bin = StackNoiseModel.bin(of: m)
                        for f in 0..<n where samples[f][c][bin].count < cap && store.isStatic(slot: f, x: x, y: y0 + y) {
                            samples[f][c][bin].append(abs(frames[f][i] - m))
                        }
                    }
                }
            }
        }
        // A deviation from the median of n is a little narrower than σ. The
        // median of the deviations, and the median frame: here the moving
        // content is a minority by construction (it's what the median left
        // out), so the extra robustness the denoise model needs would only
        // bias σ low.
        let factor = n > 1 ? Float(sqrt(Double(n) / Double(n - 1))) : 1
        return StackNoiseModel.fit(
            perFrame: samples, factor: factor, quantile: 0.5, acrossFrames: 0.5,
            encodedStep: store.isRaw ? 0 : 1 / 255)
    }

    static func medianFamily(
        _ store: AlignedFrameStore, gains: [ExposureMatch], configuration: StackCombineConfiguration,
        clipped: Bool, noise: StackNoiseModel?, progress: (@Sendable (Double) -> Void)?
    ) -> StackResult {
        let n = store.count
        let width = store.width
        let rowLength = width * 3
        let k = Float(configuration.agreementSigma)
        let contestedBelow = Float(configuration.contestedAgreement)
        var output = [Float](repeating: 0, count: store.height * rowLength)
        var agreement = [UInt8](repeating: 255, count: clipped ? store.height * width : 0)
        let bandList = bands(store.height)
        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var contested = 0
            var agreement = 0.0
        }
        let tally = Tally()
        let done = ManagedAtomicCounter()
        output.withUnsafeMutableBufferPointer { out in
            agreement.withUnsafeMutableBufferPointer { agree in
                let base = out.baseAddress!
                let agreeBase = agree.baseAddress
                DispatchQueue.concurrentPerform(iterations: bandList.count) { index in
                    let (y0, y1) = bandList[index]
                    let frames = (0..<n).map { readPadded(store, slot: $0, y0: y0, y1: y1, apron: 0, match: gains[$0]) }
                    var values = [Float](repeating: 0, count: n)
                    var contested = 0
                    var agreementSum = 0.0
                    let target = base + y0 * rowLength
                    for p in 0..<((y1 - y0) * width) {
                        var medians = SIMD3<Float>(0, 0, 0)
                        for c in 0..<3 {
                            for f in 0..<n { values[f] = frames[f][p * 3 + c] }
                            medians[c] = median(&values)
                        }
                        guard clipped, let noise else {
                            target[p * 3] = medians[0]; target[p * 3 + 1] = medians[1]; target[p * 3 + 2] = medians[2]
                            continue
                        }
                        let limit = SIMD3<Float>(
                            k * noise.sigma(channel: 0, value: medians[0]),
                            k * noise.sigma(channel: 1, value: medians[1]),
                            k * noise.sigma(channel: 2, value: medians[2]))
                        var sum = SIMD3<Float>(0, 0, 0)
                        var agreeing = 0
                        for f in 0..<n {
                            let v = SIMD3<Float>(frames[f][p * 3], frames[f][p * 3 + 1], frames[f][p * 3 + 2])
                            let d = v - medians
                            if abs(d[0]) <= limit[0] && abs(d[1]) <= limit[1] && abs(d[2]) <= limit[2] {
                                sum += v
                                agreeing += 1
                            }
                        }
                        let value = agreeing > 0 ? sum / Float(agreeing) : medians
                        target[p * 3] = value[0]; target[p * 3 + 1] = value[1]; target[p * 3 + 2] = value[2]
                        let share = Float(agreeing) / Float(n)
                        agreeBase![y0 * width + p] = UInt8(min(255, max(0, (share * 255).rounded())))
                        agreementSum += Double(share)
                        if share < contestedBelow { contested += 1 }
                    }
                    tally.lock.lock()
                    tally.contested += contested
                    tally.agreement += agreementSum
                    tally.lock.unlock()
                    progress?(Double(done.increment() + 1) / Double(bandList.count))
                }
            }
        }
        var diagnostics = StackDiagnostics()
        if clipped {
            let pixels = Double(store.width * store.height)
            diagnostics.contestedShare = Double(tally.contested) / pixels
            diagnostics.meanAgreement = tally.agreement / pixels
        }
        return StackResult(
            width: store.width, height: store.height, rgb: output, colorSpace: store.colorSpace,
            method: clipped ? .medianClippedMean : .median, frameCount: n, gains: gains.map(\.midGain), noise: noise,
            diagnostics: diagnostics, agreement: clipped ? agreement : nil)
    }

    /// Median of `values` (reordered in place); the mean of the middle two
    /// for an even count.
    @inline(__always)
    static func median(_ values: inout [Float]) -> Float {
        let n = values.count
        guard n > 1 else { return values.first ?? 0 }
        // Insertion sort: stacks are tens of frames.
        for i in 1..<n {
            let v = values[i]
            var j = i - 1
            while j >= 0 && values[j] > v {
                values[j + 1] = values[j]
                j -= 1
            }
            values[j + 1] = v
        }
        return n % 2 == 1 ? values[n / 2] : 0.5 * (values[n / 2 - 1] + values[n / 2])
    }
}
