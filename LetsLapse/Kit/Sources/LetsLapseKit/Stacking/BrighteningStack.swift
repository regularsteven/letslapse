import Foundation
import Accelerate
import CoreGraphics
import ImageIO

/// Feature 4, the concept check (docs/burst-stacking.md §4): can a sum of
/// short low-ISO raw frames stand in for one long exposure of a dark scene?
///
/// From one shoot, the first N frames are summed for every N in `counts` —
/// the same frames, so frame count is the only variable — in linear float,
/// nothing clipped until one fixed rendering (`StackOutput.preview` at
/// `exposure`) that every N shares. Per N: the rendering, luminance
/// histograms (linear and stops), the share of near-black and clipped
/// pixels, the median, and the shadows' signal-to-noise — measured from the
/// frames' own temporal noise, and set against what one N-times-longer
/// exposure would give from the shoot's fitted shot and read noise.
public enum BrighteningStack {

    public struct Configuration: Codable, Equatable, Sendable {
        public var counts: [Int] = [1, 3, 10, 20]
        /// Decode scale (1 = full size).
        public var scale: Double = 1
        /// The fixed rendering's gain on the linear sum — the same for every N.
        public var exposure: Double = 1
        /// Align when any kept frame moves more than this many pixels.
        public var alignAbovePixels: Double = 0.5
        /// Rendered luma (sRGB-encoded, 0…1) at or below which a pixel is
        /// "near black".
        public var blackLevel: Double = 0.02
        /// Linear value (after `exposure`) at or above which a pixel clips in
        /// the rendering.
        public var whiteLevel: Double = 1.0
        /// Alignment's worker count (`BurstAlignment.Configuration.workers`).
        public var workers: Int?
        public init() {}
    }

    public struct Metrics: Codable, Equatable, Sendable {
        public var count: Int
        /// Sum of the frames' exposure times, when the files say.
        public var exposureSeconds: Double?
        /// Share of pixels near black in the rendering.
        public var blackShare: Double
        /// Share of pixels with any channel at or above white.
        public var clippedShare: Double
        /// Share of pixels whose summed luminance is below zero — should be
        /// nothing: a decode that subtracts from the shadows isn't linear.
        public var negativeShare: Double
        /// Median linear luminance of the sum, and in stops below white.
        public var medianLuminance: Double
        public var medianStopsBelowWhite: Double
        public var p1Luminance: Double
        public var p99Luminance: Double
        /// Median SNR of the darkest quarter of the picture, measured from the
        /// frames' own frame-to-frame noise × √N.
        public var shadowSNR: Double
        /// The stack's and one N-times-longer exposure's shadow SNR from the
        /// fitted noise (σ² = shot·μ + read), at the shadows' level — the
        /// same model both ways, so their ratio is the price of paying the
        /// read noise N times (nil when the fit failed).
        public var shadowSNRModel: Double?
        public var shadowSNRSingleExposure: Double?
        /// 256 bins of rendered luma (0…1) and 256 bins of stops (−16…+2 EV
        /// relative to white).
        public var histogramLinear: [Int]
        public var histogramStops: [Int]
        public var previewFile: String
        public var histogramFile: String
    }

    public struct Report: Codable, Sendable {
        public var createdAt: Date
        public var sources: [String]
        public var configuration: Configuration
        public var aligned: Bool
        public var alignmentSummary: String
        public var width: Int
        public var height: Int
        public var frameExposureSeconds: Double?
        public var iso: Double?
        /// Per-frame noise fit on linear luminance: σ² = shot·μ + read.
        public var noiseShot: Double?
        public var noiseRead: Double?
        public var metrics: [Metrics]
        public var findings: [String]
        public var totalSeconds: Double
        /// Peak footprint of each phase.
        public var memory: [StackMemoryMeter.Phase]?
    }

    #if canImport(CoreImage)
    /// Runs the experiment over `urls` (the shoot's frames in capture order)
    /// and writes `report.html`, `report.json`, `preview-N.jpg` and
    /// `histogram-N.png` into `directory`.
    public static func run(
        urls: [URL],
        directory: URL,
        configuration: Configuration = Configuration(),
        log: ((String) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> Report {
        let start = Date()
        let meter = StackMemoryMeter()
        let counts = configuration.counts.filter { $0 >= 1 }.sorted()
        guard let largest = counts.last, urls.count >= 1 else { throw LapseError.noInputFrames }
        // "Sorted by timestamp": the first N must be N consecutive frames.
        let used = Array(CrowdRemoval.inCaptureOrder(urls).prefix(largest))
        StackBudget.sweepAbandonedScratch()
        try StackBudget.check(first: used[0], frames: used.count, scratch: FileManager.default.temporaryDirectory, log: log)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Alignment only when the shoot moved.
        var alignment: BurstAlignment.Result
        var alignConfiguration = BurstAlignment.Configuration()
        alignConfiguration.referenceIndex = 0
        alignConfiguration.minRelativeSharpness = 0
        alignConfiguration.workers = configuration.workers
        if used.count >= 2 {
            alignment = try BurstAlignment.align(urls: used, configuration: alignConfiguration, progress: { progress?(0.1 * $0) }, isCancelled: isCancelled)
        } else {
            guard let size = StackFrameDecoder.pixelSize(of: used[0]) else { throw LapseError.imageLoadFailed(used[0]) }
            alignment = BurstAlignment.Result(
                referenceIndex: 0, referenceName: used[0].lastPathComponent, width: size.width, height: size.height,
                frames: [BurstAlignment.Frame(
                    index: 0, name: used[0].lastPathComponent, transform: .identity, sharpness: 0, relativeSharpness: 1,
                    tiles: 0, inliers: 0, response: 1, residual: 0, kept: true, dropReason: nil, model: "reference")],
                crop: BurstAlignment.Crop(x: 0, y: 0, width: size.width & ~1, height: size.height & ~1),
                cropFraction: 1, measureSeconds: 0, configuration: alignConfiguration)
        }
        let moved = alignment.kept.map { $0.transform.maxCornerDisplacement(width: Double(alignment.width), height: Double(alignment.height)) }.max() ?? 0
        let aligned = moved > configuration.alignAbovePixels
        let alignmentSummary = aligned ? alignment.summary : String(format: "steady (largest movement %.2f px) — not aligned", moved)
        if !aligned {
            for index in alignment.frames.indices {
                alignment.frames[index].transform = .identity
                alignment.frames[index].kept = true
                alignment.frames[index].dropReason = nil
            }
            alignment.crop = BurstAlignment.Crop(x: 0, y: 0, width: alignment.width & ~1, height: alignment.height & ~1)
            alignment.cropFraction = 1
        }
        meter.mark("align")
        log?("brighten: \(alignmentSummary)")
        let store = try AlignedFrameStore.build(
            urls: used, alignment: alignment, scale: configuration.scale, colorSpace: .linearSRGB,
            progress: { progress?(0.1 + 0.5 * $0) }, isCancelled: isCancelled)
        meter.mark("decode")
        let available = store.count
        let effectiveCounts = counts.filter { $0 <= available }
        if effectiveCounts.count < counts.count {
            log?("brighten: only \(available) frames — counts above that are skipped")
        }

        // Band by band, nothing full size: each band sums its own rows frame
        // by frame and, at every count, tallies the picture that sum would
        // render — so the cost is the band, whatever the picture's size and
        // however many counts (holding one float sum per count, copied once,
        // peaked at 4.6 GB for a 33 MP shoot — 2026-11-24).
        let pixels = store.width * store.height
        let rowLength = store.width * 3
        let (wr, wg, wb) = store.colorSpace.lumaWeights
        let exposure = Float(configuration.exposure)
        let white = Float(configuration.whiteLevel)
        let previewFactor = max(1, Int(ceil(Double(max(store.width, store.height)) / 1600)))
        let previewWidth = store.width / previewFactor, previewHeight = store.height / previewFactor
        // Whole preview rows per band, so each preview row has one writer.
        let bandRows = previewFactor * max(1, 32 / previewFactor)
        let bandList = stride(from: 0, to: store.height, by: bandRows).map { ($0, min(store.height, $0 + bandRows)) }
        let snapshotAt = Dictionary(uniqueKeysWithValues: effectiveCounts.enumerated().map { ($1, $0) })
        let sampleStep = max(1, Int((Double(pixels) / 1_500_000).squareRoot().rounded(.up)))

        /// One count's picture, tallied.
        struct Tally {
            /// Luminance in 1/128-stop bins over 2⁻³⁰…2⁶ — what the
            /// percentiles are read from, instead of sorting every pixel.
            static let bins = 36 * 128
            var black = 0, clipped = 0, negative = 0
            var linear = [Int](repeating: 0, count: 256)
            var stops = [Int](repeating: 0, count: 256)
            var fine = [Int](repeating: 0, count: Tally.bins)

            mutating func add(_ other: Tally) {
                black += other.black; clipped += other.clipped; negative += other.negative
                for i in 0..<256 { linear[i] += other.linear[i]; stops[i] += other.stops[i] }
                for i in 0..<Tally.bins { fine[i] += other.fine[i] }
            }

            func percentile(_ share: Double, of total: Int) -> Double {
                let target = Int(Double(total) * share)
                var seen = 0
                for (bin, count) in fine.enumerated() {
                    seen += count
                    if seen > target { return pow(2, (Double(bin) + 0.5) / 128 - 30) }
                }
                return 0
            }
        }
        final class Shared: @unchecked Sendable {
            let lock = NSLock()
            var tallies: [Tally]
            var samples: [Int: (mean: [Float], variance: [Float])] = [:]
            init(counts: Int) { tallies = Array(repeating: Tally(), count: counts) }
        }
        let shared = Shared(counts: effectiveCounts.count)
        var previews = [[Float]](repeating: [Float](repeating: 0, count: previewWidth * previewHeight * 3), count: effectiveCounts.count)
        let previewBases = previews.indices.map { _ in
            UnsafeMutablePointer<Float>.allocate(capacity: max(1, previewWidth * previewHeight * 3))
        }
        previewBases.forEach { $0.initialize(repeating: 0, count: previewWidth * previewHeight * 3) }
        defer { previewBases.forEach { $0.deallocate() } }

        DispatchQueue.concurrentPerform(iterations: bandList.count) { index in
            let (y0, y1) = bandList[index]
            let rows = y1 - y0
            let count = rows * rowLength
            var running = [Float](repeating: 0, count: count)
            var frame = [Float](repeating: 0, count: count)
            // Noise from successive differences: Var(x₍ᵢ₊₁₎ − xᵢ) = 2σ² for a
            // static pixel, and a slow change of light (dusk) barely touches
            // it — the spread around the mean would count the fade as noise.
            var previous = [Float](repeating: 0, count: rows * store.width)
            var differenceSquares = [Float](repeating: 0, count: rows * store.width)
            var lumaSum = [Float](repeating: 0, count: rows * store.width)
            var tallies = [Tally](repeating: Tally(), count: effectiveCounts.count)
            for slot in 0..<available {
                frame.withUnsafeMutableBufferPointer { store.readRows(slot: slot, y0: y0, rows: rows, into: $0.baseAddress!) }
                vDSP_vadd(running, 1, frame, 1, &running, 1, vDSP_Length(count))
                for p in 0..<(rows * store.width) {
                    let y = wr * frame[p * 3] + wg * frame[p * 3 + 1] + wb * frame[p * 3 + 2]
                    lumaSum[p] += y
                    if slot > 0 {
                        let d = y - previous[p]
                        differenceSquares[p] += d * d
                    }
                    previous[p] = y
                }
                guard let snapshot = snapshotAt[slot + 1] else { continue }
                for p in 0..<(rows * store.width) {
                    let r = running[p * 3] * exposure, g = running[p * 3 + 1] * exposure, b = running[p * 3 + 2] * exposure
                    let y = wr * r + wg * g + wb * b
                    let rendered = StackOutput.srgbEncode(y)
                    if y < 0 { tallies[snapshot].negative += 1 }
                    if Double(rendered) <= configuration.blackLevel { tallies[snapshot].black += 1 }
                    if r >= white || g >= white || b >= white { tallies[snapshot].clipped += 1 }
                    tallies[snapshot].linear[min(255, Int(rendered * 255.999))] += 1
                    let stops = log2(max(y, 1e-9) / white)
                    tallies[snapshot].stops[min(255, max(0, Int((stops + 16) / 18 * 256)))] += 1
                    let fine = (log2(max(y, 1e-9)) + 30) * 128
                    tallies[snapshot].fine[min(Tally.bins - 1, max(0, Int(fine)))] += 1
                }
                let preview = previewBases[snapshot]
                let norm = 1 / Float(previewFactor * previewFactor)
                for py in (y0 / previewFactor)..<min(previewHeight, y1 / previewFactor) {
                    for px in 0..<previewWidth {
                        var sum = SIMD3<Float>(repeating: 0)
                        for dy in 0..<previewFactor {
                            let row = (py * previewFactor + dy - y0) * store.width
                            for dx in 0..<previewFactor {
                                let s = (row + px * previewFactor + dx) * 3
                                sum += SIMD3(running[s], running[s + 1], running[s + 2])
                            }
                        }
                        let d = (py * previewWidth + px) * 3
                        preview[d] = sum[0] * norm; preview[d + 1] = sum[1] * norm; preview[d + 2] = sum[2] * norm
                    }
                }
            }
            var means: [Float] = [], variances: [Float] = []
            let firstRow = (sampleStep - y0 % sampleStep) % sampleStep
            for y in stride(from: firstRow, to: rows, by: sampleStep) {
                for x in stride(from: 0, to: store.width, by: sampleStep) {
                    let p = y * store.width + x
                    means.append(lumaSum[p] / Float(available))
                    variances.append(available > 1 ? differenceSquares[p] / Float(2 * (available - 1)) : 0)
                }
            }
            shared.lock.lock()
            for i in tallies.indices { shared.tallies[i].add(tallies[i]) }
            shared.samples[index] = (means, variances)
            shared.lock.unlock()
        }
        for i in previews.indices {
            previews[i] = Array(UnsafeBufferPointer(start: previewBases[i], count: previewWidth * previewHeight * 3))
        }
        var lumaMean: [Float] = [], lumaVariance: [Float] = []
        for index in bandList.indices {
            guard let sample = shared.samples[index] else { continue }
            lumaMean += sample.mean; lumaVariance += sample.variance
        }
        meter.mark("sum")
        progress?(0.8)

        // Noise fit σ² = shot·μ + read over a thinned sample of pixels.
        let fit = fitNoise(mean: lumaMean, variance: lumaVariance, frames: available)
        if let fit { log?(String(format: "brighten: noise fit shot %.3g · read %.3g (σ_read %.3g)", fit.shot, fit.read, sqrt(fit.read))) }

        // Shadows: the darkest quarter of the per-frame mean.
        let sortedMeans = lumaMean.sorted()
        let shadowCut = sortedMeans[sortedMeans.count / 4]
        let shadowLevel = Double(sortedMeans[sortedMeans.count / 8])
        var shadowRatios: [Float] = []
        for p in lumaMean.indices where lumaMean[p] <= shadowCut && lumaVariance[p] > 0 {
            shadowRatios.append(max(lumaMean[p], 0) / sqrt(lumaVariance[p]))
        }
        shadowRatios.sort()
        let perFrameShadowSNR = shadowRatios.isEmpty ? 0 : Double(shadowRatios[shadowRatios.count / 2])

        let exposures = used.map { url -> Double? in
            guard let properties = StackOutput.sourceProperties(url),
                  let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return nil }
            return exif[kCGImagePropertyExifExposureTime as String] as? Double
        }
        let isoValue: Double? = StackOutput.sourceProperties(used[0])
            .flatMap { $0[kCGImagePropertyExifDictionary as String] as? [String: Any] }
            .flatMap { ($0[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue }

        var metrics: [Metrics] = []
        for (position, count) in effectiveCounts.enumerated() {
            let tally = shared.tallies[position]
            let median = tally.percentile(0.5, of: pixels)
            let n = Double(count)
            let snr = perFrameShadowSNR * sqrt(n)
            var modelled: Double?
            var single: Double?
            if let fit {
                let mu = max(shadowLevel, 0)
                let stackVariance = n * (fit.shot * mu + fit.read)
                let longVariance = fit.shot * n * mu + fit.read
                if stackVariance > 0 { modelled = n * mu / sqrt(stackVariance) }
                if longVariance > 0 { single = n * mu / sqrt(longVariance) }
            }
            let previewName = "preview-\(count).jpg"
            let histogramName = "histogram-\(count).png"
            if let image = StackOutput.preview(
                rgb: previews[position], width: previewWidth, height: previewHeight, colorSpace: store.colorSpace, exposure: exposure) {
                try StackOutput.writeJPEG(image, to: directory.appendingPathComponent(previewName))
            }
            if let chart = histogramChart(linear: tally.linear, stops: tally.stops) {
                try StackOutput.writePNG(chart, to: directory.appendingPathComponent(histogramName))
            }
            let exposureSeconds: Double? = exposures.prefix(count).allSatisfy { $0 != nil }
                ? exposures.prefix(count).compactMap { $0 }.reduce(0, +) : nil
            let entry = Metrics(
                count: count, exposureSeconds: exposureSeconds,
                blackShare: Double(tally.black) / Double(pixels), clippedShare: Double(tally.clipped) / Double(pixels),
                negativeShare: Double(tally.negative) / Double(pixels),
                medianLuminance: median, medianStopsBelowWhite: -log2(max(median, 1e-12) / Double(white)),
                p1Luminance: tally.percentile(0.01, of: pixels), p99Luminance: tally.percentile(0.99, of: pixels),
                shadowSNR: snr, shadowSNRModel: modelled, shadowSNRSingleExposure: single,
                histogramLinear: tally.linear, histogramStops: tally.stops,
                previewFile: previewName, histogramFile: histogramName)
            metrics.append(entry)
            log?(String(format: "brighten: N=%d · black %.1f%% · clipped %.2f%% · median %.4f (%.1f stops below white) · shadow SNR %.1f%@",
                        count, entry.blackShare * 100, entry.clippedShare * 100, median, entry.medianStopsBelowWhite, snr,
                        (modelled != nil && single != nil) ? String(format: " (model: stack %.1f, one long exposure %.1f)", modelled!, single!) : ""))
        }
        progress?(0.95)

        var report = Report(
            createdAt: Date(), sources: used.map(\.lastPathComponent), configuration: configuration,
            aligned: aligned, alignmentSummary: alignmentSummary, width: store.width, height: store.height,
            frameExposureSeconds: exposures.first ?? nil, iso: isoValue,
            noiseShot: fit?.shot, noiseRead: fit?.read, metrics: metrics, findings: [],
            totalSeconds: 0)
        report.findings = findings(report, configuration: configuration)
        meter.mark("render")
        log?("brighten: memory — \(meter.summary)")
        report.memory = meter.phases
        report.totalSeconds = Date().timeIntervalSince(start)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        try html(report).write(to: directory.appendingPathComponent("report.html"), atomically: true, encoding: .utf8)
        for line in report.findings { log?("brighten: \(line)") }
        progress?(1)
        return report
    }
    #endif

    // MARK: - Noise fit

    /// σ² = shot·μ + read, fitted by least squares to the median variance in
    /// each of 40 log-spaced bins of mean luminance (each pixel's variance is
    /// from `frames − 1` successive differences, so a χ² median correction
    /// brings the median back to the mean).
    static func fitNoise(mean: [Float], variance: [Float], frames: Int) -> (shot: Double, read: Double)? {
        guard frames >= 3 else { return nil }
        let positive = mean.filter { $0 > 0 }.sorted()
        guard positive.count > 1000 else { return nil }
        let low = log2(Double(positive[positive.count / 200])), high = log2(Double(positive[positive.count * 95 / 100]))
        guard high > low else { return nil }
        let binCount = 40
        var bins = [[Float]](repeating: [], count: binCount)
        for (m, v) in zip(mean, variance) where m > 0 {
            let position = (log2(Double(m)) - low) / (high - low) * Double(binCount)
            let bin = Int(position)
            // Every sample: capping each bin at its first few thousand read
            // the fit off the top rows of the picture.
            guard bin >= 0, bin < binCount else { continue }
            bins[bin].append(v)
        }
        var xs: [Double] = [], ys: [Double] = [], ws: [Double] = []
        for (index, values) in bins.enumerated() where values.count >= 100 {
            let sorted = values.sorted()
            let centre = pow(2, low + (Double(index) + 0.5) / Double(binCount) * (high - low))
            xs.append(centre)
            let k = Double(max(frames - 1, 1))
            let medianOfChiSquare = pow(1 - 2 / (9 * k), 3)  // median of χ²ₖ/k
            ys.append(Double(sorted[sorted.count / 2]) / medianOfChiSquare)
            ws.append(1 / max(Double(sorted[sorted.count / 2]), 1e-20))
        }
        guard xs.count >= 4 else { return nil }
        // Weighted LS on (μ, 1) → σ²; relative weights so the dark end counts.
        var sxx = 0.0, sx = 0.0, s1 = 0.0, sxy = 0.0, sy = 0.0
        for i in xs.indices {
            let w = ws[i]
            sxx += w * xs[i] * xs[i]; sx += w * xs[i]; s1 += w; sxy += w * xs[i] * ys[i]; sy += w * ys[i]
        }
        let det = sxx * s1 - sx * sx
        guard abs(det) > 0 else { return nil }
        let shot = (sxy * s1 - sx * sy) / det
        let read = (sxx * sy - sx * sxy) / det
        guard shot > 0 else { return nil }
        return (shot, max(read, 0))
    }

    // MARK: - Findings

    static func findings(_ report: Report, configuration: Configuration) -> [String] {
        var lines: [String] = []
        let metrics = report.metrics
        guard !metrics.isEmpty else { return ["No frames to stack."] }
        if let lifted = metrics.first(where: { $0.blackShare < 0.05 }) {
            lines.append(String(format: "Shadows lift clear of black (under 5%% of pixels near black) from N = %d (%.1f%% near black).", lifted.count, lifted.blackShare * 100))
        } else if let last = metrics.last {
            lines.append(String(format: "Shadows never clear black: at N = %d, %.1f%% of pixels are still near black.", last.count, last.blackShare * 100))
        }
        if let usable = metrics.first(where: { $0.shadowSNR >= 10 }) {
            lines.append(String(format: "Shadow detail becomes usable (SNR ≥ 10) from N = %d (SNR %.1f).", usable.count, usable.shadowSNR))
        } else if let last = metrics.last {
            lines.append(String(format: "Shadow SNR stays under 10 (%.1f at N = %d).", last.shadowSNR, last.count))
        }
        if let clips = metrics.first(where: { $0.clippedShare > 0.001 }) {
            lines.append(String(format: "Highlights start clipping (over 0.1%% of pixels) at N = %d (%.2f%%).", clips.count, clips.clippedShare * 100))
        } else if let last = metrics.last {
            lines.append(String(format: "No meaningful clipping up to N = %d (%.3f%%).", last.count, last.clippedShare * 100))
        }
        let sweet = metrics.filter { $0.blackShare < 0.05 && $0.clippedShare <= 0.001 }
        if let first = sweet.first, let last = sweet.last {
            lines.append(first.count == last.count
                ? "Sweet spot: N = \(first.count) — shadows clear and highlights intact."
                : "Sweet spot: N = \(first.count)…\(last.count) — shadows clear and highlights intact.")
        } else {
            lines.append("No count both clears the shadows and keeps the highlights under this rendering.")
        }
        if let read = report.noiseRead, let shot = report.noiseShot, let last = metrics.last,
           let single = last.shadowSNRSingleExposure, let modelled = last.shadowSNRModel, single > 0 {
            let ratio = modelled / single
            let seconds = last.exposureSeconds.map { String(format: "%.0f s", $0) } ?? "N × the frame time"
            if read <= 0 {
                lines.append(String(format: "Against one %@ exposure: no read noise measurable in this shoot (fit: shot %.3g), so the sum of %d frames is as clean in the shadows as the single exposure would be.",
                                    seconds, shot, last.count))
            } else {
                lines.append(String(format: "Against one %@ exposure: the stack keeps %.0f%% of its shadow SNR (%.1f vs %.1f, same fitted noise both ways) — the gap is read noise paid %d times (shot %.3g, read %.3g).",
                                    seconds, ratio * 100, modelled, single, last.count, shot, read))
            }
        }
        return lines
    }

    // MARK: - Report

    static func histogramChart(linear: [Int], stops: [Int]) -> CGImage? {
        let width = 512, height = 300
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func draw(_ bins: [Int], in rect: CGRect, color: CGColor) {
            // Square-root scale so a spike at black doesn't flatten the rest.
            let peak = sqrt(Double(bins.max() ?? 1))
            guard peak > 0 else { return }
            context.setFillColor(color)
            let barWidth = rect.width / CGFloat(bins.count)
            for (i, value) in bins.enumerated() {
                let h = CGFloat(sqrt(Double(value)) / peak) * rect.height
                context.fill(CGRect(x: rect.minX + CGFloat(i) * barWidth, y: rect.minY, width: max(barWidth, 1), height: h))
            }
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.25))
            context.stroke(rect)
        }
        // Top: rendered value 0…1. Bottom: stops −16…+2 relative to white.
        draw(linear, in: CGRect(x: 8, y: 158, width: width - 16, height: 134), color: CGColor(red: 1, green: 0.70, blue: 0.25, alpha: 1))
        draw(stops, in: CGRect(x: 8, y: 8, width: width - 16, height: 134), color: CGColor(red: 0.76, green: 0.42, blue: 0, alpha: 1))
        // Mark white (0 EV) on the stops chart.
        let whiteX = 8 + CGFloat(16.0 / 18.0) * CGFloat(width - 16)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.6))
        context.stroke(CGRect(x: whiteX, y: 8, width: 0.5, height: 134))
        return context.makeImage()
    }

    static func html(_ report: Report) -> String {
        func pct(_ v: Double) -> String { String(format: "%.2f%%", v * 100) }
        let columns = report.metrics.map { m -> String in
            """
            <section class="col">
              <h2>N = \(m.count)\(m.exposureSeconds.map { String(format: " · %.1f s total", $0) } ?? "")</h2>
              <img src="\(m.previewFile)" alt="N = \(m.count)">
              <img src="\(m.histogramFile)" alt="histogram N = \(m.count)">
              <table>
                <tr><th>Near black</th><td>\(pct(m.blackShare))</td></tr>
                <tr><th>Clipped</th><td>\(pct(m.clippedShare))</td></tr>
                <tr><th>Median luminance</th><td>\(String(format: "%.4f · %.1f stops below white", m.medianLuminance, m.medianStopsBelowWhite))</td></tr>
                <tr><th>p1 / p99</th><td>\(String(format: "%.5f / %.3f", m.p1Luminance, m.p99Luminance))</td></tr>
                <tr><th>Shadow SNR</th><td>\(String(format: "%.1f measured", m.shadowSNR))\((m.shadowSNRModel != nil && m.shadowSNRSingleExposure != nil) ? String(format: " · model %.1f vs one long exposure %.1f", m.shadowSNRModel!, m.shadowSNRSingleExposure!) : "")</td></tr>
              </table>
            </section>
            """
        }.joined(separator: "\n")
        let findings = report.findings.map { "<li>\($0)</li>" }.joined()
        let frameLine = [
            report.frameExposureSeconds.map { String(format: "%.3g s frames", $0) },
            report.iso.map { "ISO \(Int($0))" },
            "\(report.width)×\(report.height)",
            report.alignmentSummary,
        ].compactMap { $0 }.joined(separator: " · ")
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Brightening stack</title>
        <style>
          :root { color-scheme: dark; --ink: #1C1C1E; --amber: #FFB340; --accent: #C36A00; }
          body { margin: 0; padding: 24px 16px; background: var(--ink); color: #eee; font: 14px/1.5 -apple-system, system-ui, sans-serif; }
          h1 { font-size: 20px; margin: 0 0 4px; } h2 { font-size: 15px; margin: 0 0 8px; color: var(--amber); }
          .meta { color: #aaa; margin-bottom: 16px; }
          .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(280px, 1fr)); gap: 16px; }
          .col img { width: 100%; display: block; margin-bottom: 8px; border-radius: 4px; }
          table { width: 100%; border-collapse: collapse; font-size: 13px; }
          th { text-align: left; font-weight: 500; color: #aaa; padding: 2px 8px 2px 0; } td { padding: 2px 0; }
          ul { padding-left: 20px; } li { margin: 4px 0; }
          .note { color: #888; font-size: 12px; margin-top: 16px; }
        </style></head><body>
        <h1>Brightening stack</h1>
        <div class="meta">\(report.sources.first ?? "") … \(report.sources.last ?? "") · \(frameLine)</div>
        <ul>\(findings)</ul>
        <div class="grid">\(columns)</div>
        <p class="note">Every column: the first N frames summed in linear float (nothing clipped before the sum), then one fixed rendering — gain \(String(format: "%.2f", report.configuration.exposure)), the sRGB curve, clipped at white. Histograms: top, rendered value 0…1; bottom, stops −16…+2 relative to white (line at white); square-root counts. Shadow SNR is the median over the darkest quarter, from the frames' own frame-to-frame noise × √N; the model pair uses the fitted shot and read noise (σ² = shot·μ + read) for the stack (read noise N times) and for one N-times-longer exposure (once).</p>
        </body></html>
        """
    }
}
