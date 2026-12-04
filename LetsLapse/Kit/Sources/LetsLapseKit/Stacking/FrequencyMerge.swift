import Foundation
import Accelerate

/// The denoise blend's merge: a robust mean taken per spatial frequency
/// rather than per pixel — the pairwise frequency-domain merge Google
/// published for HDR+ (Hasinoff et al., "Burst photography for high dynamic
/// range and low-light imaging on mobile cameras", SIGGRAPH Asia 2016, §5),
/// run here on the aligned frames.
///
/// Why per frequency: a handheld burst's other frames are softer than the
/// sharpest one (hand shake inside each exposure) and sit a fraction of a
/// pixel off in places (parallax a homography can't take out). A per-pixel
/// mean of them softens the reference's edges, whatever the rejection rule —
/// measured 2026-11-21 on the metro burst: every aligned frame 5–15 % softer
/// than the reference at the panel seams, the spatial robust mean 6–10 %
/// softer. Per frequency, each frame's component is pulled toward the
/// reference's by how far it is from it relative to the noise:
///
///     A = |D|² / (|D|² + c·σ²_D),   D = T_ref − T_frame
///     T_out = T_ref + (1/N)·Σ (1 − A)·(T_frame − T_ref)
///
/// so where frames agree (low frequencies, and the noise-dominated highs of a
/// static scene) they average and the noise falls; where a frame lacks
/// detail the reference has, or something moved, or its exposure is off,
/// that component comes from the reference.
///
/// Tiles of `tile`² pixels, half-overlapped, periodic-Hann windowed (the
/// windows sum to exactly one, so overlap-add needs no normalisation), per
/// channel, in linear light.
public enum FrequencyMerge {

    public struct Configuration: Codable, Equatable, Sendable {
        /// Tile edge, a power of two.
        public var tile: Int = 16
        /// `c` above: higher averages more (and rejects less). HDR+ used 8;
        /// on the 2026-11-21 metro burst (soft, AE-shifted frames) 8 kept
        /// 93–97 % of the reference's edge contrast at 1.7–1.9× less noise,
        /// 4 kept 96–98 % at 1.6–1.7×, 2 kept 98–99 % at 1.5×.
        public var strength: Double = 4

        public init() {}
    }

    /// Per-pixel noise of a frame-minus-reference difference, per channel
    /// and level — measured from the static regions like the other models.
    static func estimateDifferenceNoise(_ store: AlignedFrameStore, matches: [ExposureMatch]) -> StackNoiseModel {
        let empty = [[Float]](repeating: [], count: StackNoiseModel.binCount)
        var samples = [[[[Float]]]](repeating: [empty, empty, empty], count: store.count)
        let cap = 800
        let bandList = StackCombiner.bands(store.height)
        let pick = Swift.stride(from: bandList.count / 24, to: bandList.count, by: max(1, bandList.count / 16)).map { bandList[$0] }
        let rowLength = store.width * 3
        let stepX = max(1, store.width / 400)
        for (y0, y1) in pick {
            let reference = StackCombiner.readPadded(store, slot: store.referenceSlot, y0: y0, y1: y1, apron: 0, match: .identity)
            for slot in 0..<store.count where slot != store.referenceSlot {
                let frame = StackCombiner.readPadded(store, slot: slot, y0: y0, y1: y1, apron: 0, match: matches[slot])
                for y in stride(from: 0, to: y1 - y0, by: 2) {
                    for x in stride(from: (y / 2) % stepX, to: store.width, by: stepX) where store.isStatic(slot: slot, x: x, y: y0 + y) {
                        for c in 0..<3 {
                            let i = y * rowLength + x * 3 + c
                            let bin = StackNoiseModel.bin(of: reference[i])
                            if samples[slot][c][bin].count < cap { samples[slot][c][bin].append(abs(frame[i] - reference[i])) }
                        }
                    }
                }
            }
        }
        return StackNoiseModel.fit(perFrame: samples, factor: 1, encodedStep: store.isRaw ? 0 : 1 / 255)
    }

    static func merge(
        _ store: AlignedFrameStore, matches: [ExposureMatch], noise: StackNoiseModel,
        configuration: Configuration, progress: (@Sendable (Double) -> Void)?
    ) -> StackResult {
        let t = configuration.tile
        let s = t / 2
        let log2t = vDSP_Length(Int(log2(Double(t))))
        let width = store.width, height = store.height
        let n = store.count
        let ref = store.referenceSlot
        // Tile origins: from −s so every pixel is covered by exactly the
        // overlapping windows that sum to one.
        let columns = (width + s - 1) / s + 1
        let tileRows = (height + s - 1) / s + 1
        let window: [Float] = (0..<t).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(t)) }
        var window2D = [Float](repeating: 0, count: t * t)
        for y in 0..<t { for x in 0..<t { window2D[y * t + x] = window[y] * window[x] } }
        let windowEnergy = window2D.reduce(0) { $0 + $1 * $1 }
        let c = Float(configuration.strength)
        guard let setup = vDSP_create_fftsetup(log2t, FFTRadix(kFFTRadix2)) else {
            fatalError("vDSP_create_fftsetup failed for \(t)")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        // The result's own storage: written in place, never copied out.
        var merged = [Float](repeating: 0, count: width * height * 3)

        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var frameUse: [Double]
            var used: [Int]
            var referenceOnly = 0
            var tiles = 0
            init(frames: Int) {
                frameUse = Array(repeating: 0, count: frames)
                used = Array(repeating: 0, count: frames * 4 + 1)
            }
        }
        let tally = Tally(frames: n)
        let done = ManagedAtomicCounter()
        let rowLength = width * 3

        // Even tile rows, then odd: neighbours overlap, alternate rows don't.
        merged.withUnsafeMutableBufferPointer { mergedBuffer in
        let output = mergedBuffer.baseAddress!
        for parity in 0..<2 {
            let jobs = Array(stride(from: parity, to: tileRows, by: 2))
            DispatchQueue.concurrentPerform(iterations: jobs.count) { job in
                let j = jobs[job]
                let top = j * s - s
                // The tile row's pixels for every frame, edge-replicated.
                let y0 = max(0, top), y1 = min(height, top + t)
                guard y0 < y1 else { return }
                var rows = [[Float]](repeating: [], count: n)
                for f in 0..<n {
                    rows[f] = StackCombiner.readPadded(store, slot: f, y0: y0, y1: y1, apron: 0, match: f == ref ? .identity : matches[f])
                }
                var re = [[Float]](repeating: [Float](repeating: 0, count: t * t), count: n)
                var im = [[Float]](repeating: [Float](repeating: 0, count: t * t), count: n)
                var outRe = [Float](repeating: 0, count: t * t)
                var outIm = [Float](repeating: 0, count: t * t)
                var frameUse = [Double](repeating: 0, count: n)
                var used = [Int](repeating: 0, count: n * 4 + 1)
                var referenceOnly = 0
                var tiles = 0
                for i in 0..<columns {
                    let left = i * s - s
                    var accepted = [Float](repeating: 0, count: n)
                    // Σ over coefficients of the output's noise variance as a
                    // share of one frame's: (1 − Σkeep/N)² + Σkeep²/N².
                    var varianceShare: Float = 0
                    for channel in 0..<3 {
                        var level: Float = 0
                        for f in 0..<n {
                            // Windowed tile, edge-replicated.
                            for y in 0..<t {
                                let sy = min(max(top + y, 0), height - 1) - y0
                                let sourceRow = sy * rowLength
                                for x in 0..<t {
                                    let sx = min(max(left + x, 0), width - 1)
                                    let v = rows[f][sourceRow + sx * 3 + channel]
                                    re[f][y * t + x] = v * window2D[y * t + x]
                                    if f == ref { level += v * window2D[y * t + x] }
                                }
                            }
                            for k in 0..<(t * t) { im[f][k] = 0 }
                            re[f].withUnsafeMutableBufferPointer { r in
                                im[f].withUnsafeMutableBufferPointer { m in
                                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                                    vDSP_fft2d_zip(setup, &split, 1, 0, log2t, log2t, FFTDirection(kFFTDirection_Forward))
                                }
                            }
                        }
                        // σ² of one coefficient of a windowed difference.
                        let mean = level / Float(t * t / 4)
                        let sigma = noise.sigma(channel: channel, value: max(mean, 1e-7))
                        let noiseVariance = c * sigma * sigma * windowEnergy
                        let inverseN = 1 / Float(n)
                        for k in 0..<(t * t) {
                            var sumRe: Float = 0, sumIm: Float = 0
                            var keepSum: Float = 0, keepSquares: Float = 0
                            let rr = re[ref][k], ri = im[ref][k]
                            for f in 0..<n where f != ref {
                                let dr = rr - re[f][k], di = ri - im[f][k]
                                let d2 = dr * dr + di * di
                                let keep = noiseVariance / (d2 + noiseVariance) // 1 − A
                                sumRe -= keep * dr
                                sumIm -= keep * di
                                if k != 0 { accepted[f] += keep }
                                keepSum += keep
                                keepSquares += keep * keep
                            }
                            if k != 0 {
                                let lead = 1 - keepSum * inverseN
                                varianceShare += lead * lead + keepSquares * inverseN * inverseN
                            }
                            outRe[k] = rr + sumRe / Float(n)
                            outIm[k] = ri + sumIm / Float(n)
                        }
                        outRe.withUnsafeMutableBufferPointer { r in
                            outIm.withUnsafeMutableBufferPointer { m in
                                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                                vDSP_fft2d_zip(setup, &split, 1, 0, log2t, log2t, FFTDirection(kFFTDirection_Inverse))
                            }
                        }
                        // Overlap-add (the windows already sum to one).
                        let scale = 1 / Float(t * t)
                        for y in 0..<t {
                            let oy = top + y
                            guard oy >= 0 && oy < height else { continue }
                            for x in 0..<t {
                                let ox = left + x
                                guard ox >= 0 && ox < width else { continue }
                                output[(oy * width + ox) * 3 + channel] += outRe[y * t + x] * scale
                            }
                        }
                    }
                    // How much of each frame this tile used (mean 1 − A over
                    // the non-DC coefficients of the three channels), and the
                    // effective number of frames averaged — what the noise
                    // actually falls by (variance ÷ that).
                    for f in 0..<n where f != ref {
                        frameUse[f] += Double(accepted[f] / Float(3 * (t * t - 1)))
                    }
                    let frames = Float(3 * (t * t - 1)) / max(varianceShare, 1e-6)
                    frameUse[ref] += 1
                    used[min(used.count - 1, Int(frames * 4))] += 1
                    if frames < 1.5 { referenceOnly += 1 }
                    tiles += 1
                }
                tally.lock.lock()
                for f in 0..<n { tally.frameUse[f] += frameUse[f] }
                for k in used.indices { tally.used[k] += used[k] }
                tally.referenceOnly += referenceOnly
                tally.tiles += tiles
                tally.lock.unlock()
                progress?(Double(done.increment() + 1) / Double(tileRows))
            }
        }
        }

        var diagnostics = StackDiagnostics()
        let tiles = Double(max(tally.tiles, 1))
        diagnostics.frameUse = tally.frameUse.map { $0 / tiles }
        diagnostics.referenceOnlyShare = Double(tally.referenceOnly) / tiles
        diagnostics.rejectedShare = n > 1 ? 1 - (diagnostics.frameUse.reduce(0, +) - 1) / Double(n - 1) : 0
        var running = 0
        for (bin, count) in tally.used.enumerated() {
            running += count
            if Double(running) >= tiles / 2 { diagnostics.medianFramesUsed = Double(bin) / 4 + 0.125; break }
        }
        return StackResult(
            width: width, height: height, rgb: merged,
            colorSpace: store.colorSpace, method: .robustMean, frameCount: n,
            gains: matches.map(\.midGain), noise: noise, diagnostics: diagnostics, agreement: nil)
    }
}
