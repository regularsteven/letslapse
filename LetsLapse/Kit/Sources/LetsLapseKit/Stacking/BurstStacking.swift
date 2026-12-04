import Foundation
import Accelerate
import CoreGraphics
import ImageIO

/// The burst-stacking outputs (docs/burst-stacking.md): new pictures made
/// from a shoot's kept frames — never a change to the frames, or to the
/// long-exposure blend beside them.
///
/// - `denoise` — a Photo burst into one crisp moment with the noise of many
///   (`StackMethod.robustMean` on the aligned frames).
/// - `CrowdRemoval.run` — an interval shoot into one still of the scene
///   without the people (`StackMethod.medianClippedMean`, a window the app
///   picks and widens until the result is clean).
/// - `BrighteningStack.run` — the dark-scene sum experiment (a report).
public enum BurstStacking {

    /// What a stack run did, written beside its output as JSON.
    public struct Report: Codable, Sendable {
        public var kind: String
        public var createdAt: Date
        public var sources: [String]
        public var alignment: BurstAlignment.Result
        public var method: StackMethod
        public var combine: StackCombineConfiguration
        public var diagnostics: StackDiagnostics
        public var gains: [Double]
        public var matches: [ExposureMatch]?
        public var noise: StackNoiseModel?
        public var outputFile: String
        public var outputWidth: Int
        public var outputHeight: Int
        public var decodeSeconds: Double
        public var totalSeconds: Double
        public var summary: String
        /// Crowd removal only: every window tried.
        public var windows: [CrowdRemoval.WindowTrial]?
        /// Peak footprint of each phase.
        public var memory: [StackMemoryMeter.Phase]?
        /// How the picture was made — what the app keeps with it.
        public var recipe: StackRecipe?

        public func write(to url: URL) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(self).write(to: url, options: .atomic)
        }
    }

    public struct Output {
        /// The picture: `.dng` for raw sources, `.png` (16-bit) otherwise.
        public var url: URL
        public var report: Report
        /// The combined picture, still in memory, for previews.
        public var result: StackResult
        /// The reference frame aligned and cropped like the stack, for an A/B
        /// — a whole frame of floats, so only when `keepReference` asked.
        public var reference: [Float]?
    }

    public struct DenoiseConfiguration: Codable, Equatable, Sendable {
        public var alignment = BurstAlignment.Configuration()
        public var combine = StackCombineConfiguration(method: .robustMean)
        /// Decode scale (1 = full size).
        public var scale: Double = 1
        /// What a stack of rendered frames is written as (raw frames make a
        /// DNG): the command line keeps the 16-bit PNG, the app a 10-bit HEIC.
        public var pictureFormat: StackPictureFormat = .png16
        /// Scale the lined-up overlap back to the frames' own size (HEIC only).
        public var scaleBackToFrame = false
        public init() {}
    }

    /// The file extension the output of `urls` will carry.
    public static func outputExtension(for urls: [URL], format: StackPictureFormat = .png16) -> String {
        urls.allSatisfy(ImportedStills.isRaw) ? "dng" : (format == .heic10 ? "heic" : "png")
    }

    #if canImport(CoreImage)
    /// Feature 2: one burst into one denoised still — `render(.denoise, …)`.
    public static func denoise(
        urls: [URL],
        output: URL,
        configuration: DenoiseConfiguration = DenoiseConfiguration(),
        keepReference: Bool = false,
        log: ((String) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> Output {
        try render(.denoise, urls: urls, output: output, configuration: configuration,
                   keepReference: keepReference, log: log, progress: progress, isCancelled: isCancelled)
    }

    /// One picture from aligned frames: `.denoise` (robust mean per
    /// frequency), `.brighten` (their light added, held just below
    /// clipping) or `.stabilised` (the plain long exposure, lined up).
    /// `alignment`, when given, is a committed analysis (a burst's
    /// `framing.json`) for exactly these `urls` in this order, and `analysis`
    /// its review date for the recipe; nil measures the frames afresh.
    /// `output` is the path without its extension — `.dng` for raw frames,
    /// `.png` (16-bit) otherwise.
    public static func render(
        _ kind: StackRecipe.Kind,
        urls: [URL],
        output: URL,
        alignment given: BurstAlignment.Result? = nil,
        analysis: Date? = nil,
        configuration: DenoiseConfiguration = DenoiseConfiguration(),
        keepReference: Bool = false,
        log: ((String) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> Output {
        precondition(kind != .crowd, "crowd removal picks its own frames: CrowdRemoval.run")
        guard urls.count >= 2 else { throw LapseError.noInputFrames }
        StackBudget.sweepAbandonedScratch()
        try StackBudget.check(first: urls[0], frames: urls.count, scratch: FileManager.default.temporaryDirectory, log: log)
        let start = Date()
        let meter = StackMemoryMeter()
        let alignment: BurstAlignment.Result
        let usedGiven = given.map { $0.frames.count == urls.count } ?? false
        if let given, usedGiven {
            alignment = given
            log?("stack: using the committed analysis — \(alignment.summary)")
        } else {
            alignment = try BurstAlignment.align(
                urls: urls, configuration: configuration.alignment,
                progress: { progress?(0.25 * $0) }, isCancelled: isCancelled)
            log?("stack: \(alignment.summary) (\(String(format: "%.1f", alignment.measureSeconds)) s)")
        }
        meter.mark("align")
        for frame in alignment.dropped {
            log?("stack: dropped \(frame.name) — \(frame.dropReason ?? "?") (sharpness \(String(format: "%.2f", frame.relativeSharpness)), \(frame.inliers)/\(frame.tiles) tiles)")
        }
        let store = try AlignedFrameStore.build(
            urls: urls, alignment: alignment, scale: configuration.scale,
            progress: { progress?(0.25 + 0.5 * $0) }, isCancelled: isCancelled)
        meter.mark("decode")
        if isCancelled?() == true { throw CancellationError() }
        let combine: StackCombineConfiguration
        switch kind {
        case .denoise: combine = configuration.combine
        case .brighten: combine = StackCombineConfiguration(method: .sum)
        case .stabilised, .crowd: combine = StackCombineConfiguration(method: .mean)
        }
        var result = StackCombiner.combine(store, configuration: combine, progress: { progress?(0.75 + 0.2 * $0) })
        meter.mark("combine")
        // Brighten: every frame's light, then held so the brightest
        // highlights stay just under what the file can hold.
        var heldGain = 1.0
        if kind == .brighten {
            let white = store.isRaw ? Float(1 << StackOutput.headroomStops) * 0.98 : 1
            let top = highlightLevel(result)
            if top > white {
                let gain = white / top
                result.rgb.withUnsafeMutableBufferPointer { buffer in
                    var g = gain
                    vDSP_vsmul(buffer.baseAddress!, 1, &g, buffer.baseAddress!, 1, vDSP_Length(buffer.count))
                }
                heldGain = Double(gain)
            }
        }
        let referenceURL = urls[alignment.referenceIndex]
        let written = try StackOutput.write(
            result, reference: referenceURL, isRaw: store.isRaw, to: output, format: configuration.pictureFormat,
            frameSize: configuration.scaleBackToFrame ? (alignment.width, alignment.height) : nil)
        let url = written.url
        meter.mark("write")
        log?("stack: memory — \(meter.summary)")
        progress?(1)
        let used = result.diagnostics.medianFramesUsed
        var summary: String
        var settings: [String: Double] = ["frames": Double(store.count)]
        switch kind {
        case .denoise:
            let stops = log2(sqrt(max(used, 1)))
            summary = "\(store.count) of \(urls.count) frames · ≈\(String(format: "%.1f", stops)) stops cleaner"
            if result.diagnostics.referenceOnlyShare > 0.001 {
                summary += String(format: " · %.0f%% kept from the moment alone", result.diagnostics.referenceOnlyShare * 100)
            }
            settings["strength"] = configuration.combine.frequency.strength
            log?("stack: frame use \(result.diagnostics.frameUse.map { String(format: "%.2f", $0) }.joined(separator: " "))")
        case .brighten:
            let light = Double(store.count) * heldGain
            summary = heldGain < 1
                ? "\(store.count) frames' light · held at ×\(String(format: "%.1f", light)) to keep the highlights"
                : "\(store.count) frames' light · ×\(store.count)"
            if !store.isRaw { summary += " · approximate on JPEG frames" }
            settings["gain"] = heldGain
        case .stabilised, .crowd:
            summary = "\(store.count) frames lined up and averaged"
        }
        log?("stack: \(kind.title) · \(summary)")
        let recipe = StackRecipe(
            kind: kind, frames: store.entries.map(\.name), referenceName: alignment.referenceName,
            sources: urls.map(\.lastPathComponent),
            analysisReviewedAt: usedGiven ? analysis : nil, settings: settings)
        let report = Report(
            kind: kind.rawValue, createdAt: Date(), sources: urls.map(\.lastPathComponent),
            alignment: alignment, method: result.method, combine: combine,
            diagnostics: result.diagnostics, gains: result.gains, matches: result.matches, noise: result.noise, outputFile: url.lastPathComponent,
            outputWidth: written.width, outputHeight: written.height, decodeSeconds: store.decodeSeconds,
            totalSeconds: Date().timeIntervalSince(start), summary: "\(kind.title) · \(summary)", windows: nil,
            memory: meter.phases, recipe: recipe)
        return Output(url: url, report: report, result: result, reference: keepReference ? store.frame(store.referenceSlot) : nil)
    }

    /// The level the brightest 0.05 % of the picture reaches (any channel),
    /// from a thinned sample — what Brighten holds under the file's white.
    static func highlightLevel(_ result: StackResult) -> Float {
        let pixels = result.width * result.height
        let step = max(1, pixels / 400_000)
        var tops: [Float] = []
        tops.reserveCapacity(pixels / step + 1)
        var p = 0
        while p < pixels {
            let i = p * 3
            tops.append(max(result.rgb[i], result.rgb[i + 1], result.rgb[i + 2]))
            p += step
        }
        tops.sort()
        return tops.isEmpty ? 0 : tops[min(tops.count - 1, Int(Double(tops.count) * 0.9995))]
    }
    #endif
}

/// Feature 3: one clean still of a crowded scene from an interval shoot
/// (docs/burst-stacking.md §3). The app picks the frames: ~`frameCount`
/// frames in as short a span as possible around `anchor`; if too much of the
/// result is contested (a figure lingered, the light moved), the same number
/// of frames is spread over a wider span and tried again, up to `maxSpan`.
/// The search runs at `searchScale`; only the chosen window is rendered at
/// full size.
public enum CrowdRemoval {

    /// Frames spanning less than this can't lose a crowd: people walking
    /// through are still in every frame (the app greys the tool out).
    public static let minimumSpanSeconds: Double = 30

    public struct Configuration: Codable, Equatable, Sendable {
        /// Frames per stack.
        public var frameCount: Int = 10
        /// Where in the shoot the window centres, 0 (start) … 1 (end).
        public var anchor: Double = 0.5
        /// Each retry spreads the frames over this many times the span.
        public var growth: Double = 2
        /// The widest window tried, in frames (nil: the whole shoot) …
        public var maxSpanFrames: Int?
        /// … and in seconds of shoot time, when timestamps are known.
        public var maxSpanSeconds: Double? = 3600
        /// A result with no more than this share of contested pixels is
        /// accepted.
        public var acceptContestedShare: Double = 0.005
        public var maxTrials: Int = 6
        /// Decode scale while searching (the final render is full size).
        public var searchScale: Double = 0.5
        public var combine: StackCombineConfiguration = StackCombineConfiguration(method: .medianClippedMean)
        /// As `BurstStacking.DenoiseConfiguration`'s.
        public var pictureFormat: StackPictureFormat = .png16
        public var scaleBackToFrame = false
        public var alignment: BurstAlignment.Configuration = {
            var configuration = BurstAlignment.Configuration()
            // People coming and going change a frame's texture more than a
            // tripod's blur does; only a really soft frame is dropped.
            configuration.minRelativeSharpness = 0.35
            configuration.minCropFraction = 0.9
            return configuration
        }()

        public init() {}
    }

    public struct WindowTrial: Codable, Equatable, Sendable {
        /// Source indices stacked.
        public var frames: [Int]
        public var spanFrames: Int
        public var spanSeconds: Double?
        public var kept: Int
        public var contestedShare: Double
        public var meanAgreement: Double
        public var accepted: Bool
    }

    /// `count` indices evenly spread over a span of `span` frames centred on
    /// `anchor`, inside `0..<total`.
    public static func window(total: Int, count: Int, span: Int, anchor: Double) -> [Int] {
        let n = min(count, total)
        let span = min(max(span, n), total)
        let centre = anchor * Double(total - 1)
        var start = Int((centre - Double(span - 1) / 2).rounded())
        start = min(max(start, 0), total - span)
        guard n > 1 else { return [start + span / 2] }
        var picked: [Int] = []
        for i in 0..<n {
            let index = start + Int((Double(i) * Double(span - 1) / Double(n - 1)).rounded())
            if picked.last != index { picked.append(index) }
        }
        return picked
    }

    /// Capture times for `urls`: each file's own EXIF time (with its
    /// sub-seconds) when every file has one — order-independent — else the
    /// shoot's `frames.timestamps` sidecar, which is indexed by position and
    /// so only right when `urls` are already in capture order; nil when
    /// neither says.
    public static func captureTimes(_ urls: [URL]) -> [Date]? {
        if let times = exifCaptureTimes(urls) { return times }
        if let stamps = FrameTimestamps.load(besideFrames: urls), stamps.entries.count == urls.count {
            return stamps.entries.map(\.captureTime)
        }
        return nil
    }

    static func exifCaptureTimes(_ urls: [URL]) -> [Date]? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        var dates: [Date] = []
        for url in urls {
            guard let properties = StackOutput.sourceProperties(url),
                  let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
                  let text = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
                  var date = formatter.date(from: text) else { return nil }
            if let sub = exif[kCGImagePropertyExifSubsecTimeOriginal as String] as? String, let fraction = Double("0." + sub) {
                date += fraction
            }
            dates.append(date)
        }
        return dates
    }

    /// `urls` in capture order by their own EXIF times (stable: equal times
    /// keep the given order), or as given when not every file says. A
    /// folder listed alphabetically puts `-10` before `-2`; on 2026-11-21 the
    /// brightening experiment's "first 3 frames" of an imported shoot were
    /// frames 1, 10 and 100, spread over the whole dusk.
    public static func inCaptureOrder(_ urls: [URL]) -> [URL] {
        guard let times = exifCaptureTimes(urls) else { return urls }
        return urls.indices.sorted { times[$0] != times[$1] ? times[$0] < times[$1] : $0 < $1 }.map { urls[$0] }
    }

    #if canImport(CoreImage)
    public static func run(
        urls: [URL],
        output: URL,
        configuration: Configuration = Configuration(),
        keepReference: Bool = false,
        log: ((String) -> Void)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> BurstStacking.Output {
        guard urls.count >= 3 else { throw LapseError.noInputFrames }
        StackBudget.sweepAbandonedScratch()
        try StackBudget.check(first: urls[0], frames: configuration.frameCount, scratch: FileManager.default.temporaryDirectory, log: log)
        let start = Date()
        let meter = StackMemoryMeter()
        let urls = inCaptureOrder(urls)
        let times = captureTimes(urls)
        let total = urls.count
        let maxSpan = min(total, configuration.maxSpanFrames ?? total)
        var trials: [WindowTrial] = []
        var best: (trial: WindowTrial, alignment: BurstAlignment.Result, indices: [Int])?
        var span = configuration.frameCount
        for attempt in 0..<configuration.maxTrials {
            if isCancelled?() == true { throw CancellationError() }
            let indices = window(total: total, count: configuration.frameCount, span: span, anchor: configuration.anchor)
            let actualSpan = (indices.last ?? 0) - (indices.first ?? 0) + 1
            let seconds = times.map { $0[indices.last!].timeIntervalSince($0[indices.first!]) }
            if attempt > 0, let seconds, let limit = configuration.maxSpanSeconds, seconds > limit { break }
            let windowURLs = indices.map { urls[$0] }
            let alignment = try BurstAlignment.align(urls: windowURLs, configuration: configuration.alignment, isCancelled: isCancelled)
            let store = try AlignedFrameStore.build(urls: windowURLs, alignment: alignment, scale: configuration.searchScale, isCancelled: isCancelled)
            let result = StackCombiner.combine(store, configuration: configuration.combine)
            let accepted = result.diagnostics.contestedShare <= configuration.acceptContestedShare
            let trial = WindowTrial(
                frames: indices, spanFrames: actualSpan, spanSeconds: seconds, kept: store.count,
                contestedShare: result.diagnostics.contestedShare,
                meanAgreement: result.diagnostics.meanAgreement, accepted: accepted)
            trials.append(trial)
            log?(String(format: "crowd: window %d frames over %d (%@) · kept %d · contested %.2f%% · agreement %.3f%@",
                        indices.count, actualSpan, seconds.map { String(format: "%.0f s", $0) } ?? "?",
                        store.count, trial.contestedShare * 100, trial.meanAgreement, accepted ? " · accepted" : ""))
            progress?(Double(attempt + 1) / Double(configuration.maxTrials + 1) * 0.6)
            if best == nil || trial.contestedShare < best!.trial.contestedShare {
                best = (trial, alignment, indices)
            }
            if accepted || actualSpan >= maxSpan { break }
            span = min(maxSpan, Int((Double(span) * configuration.growth).rounded()))
        }
        guard let best else { throw LapseError.noInputFrames }
        meter.mark("search")
        // The chosen window at full size.
        let windowURLs = best.indices.map { urls[$0] }
        let store = try AlignedFrameStore.build(
            urls: windowURLs, alignment: best.alignment, scale: 1,
            progress: { progress?(0.6 + 0.25 * $0) }, isCancelled: isCancelled)
        meter.mark("decode")
        let result = StackCombiner.combine(store, configuration: configuration.combine, progress: { progress?(0.85 + 0.1 * $0) })
        meter.mark("combine")
        let referenceURL = windowURLs[best.alignment.referenceIndex]
        let written = try StackOutput.write(
            result, reference: referenceURL, isRaw: store.isRaw, to: output, format: configuration.pictureFormat,
            frameSize: configuration.scaleBackToFrame ? (best.alignment.width, best.alignment.height) : nil)
        let url = written.url
        meter.mark("write")
        log?("crowd: memory — \(meter.summary)")
        progress?(1)
        let spanText = best.trial.spanSeconds.map { Self.duration($0) } ?? "\(best.trial.spanFrames) frames"
        var summary = "Crowd removed · \(store.count) photos over \(spanText)"
        if result.diagnostics.contestedShare > configuration.acceptContestedShare {
            summary += String(format: " · %.0f%% kept changing (moving light or a lingering figure)", result.diagnostics.contestedShare * 100)
        }
        log?("crowd: \(summary)")
        let report = BurstStacking.Report(
            kind: "crowd", createdAt: Date(), sources: windowURLs.map(\.lastPathComponent),
            alignment: best.alignment, method: result.method, combine: configuration.combine,
            diagnostics: result.diagnostics, gains: result.gains, matches: result.matches, noise: result.noise, outputFile: url.lastPathComponent,
            outputWidth: written.width, outputHeight: written.height, decodeSeconds: store.decodeSeconds,
            totalSeconds: Date().timeIntervalSince(start), summary: summary, windows: trials, memory: meter.phases,
            recipe: StackRecipe(
                kind: .crowd, frames: store.entries.map(\.name), referenceName: best.alignment.referenceName,
                sources: urls.map(\.lastPathComponent), analysisReviewedAt: nil,
                settings: ["frames": Double(store.count), "spanFrames": Double(best.trial.spanFrames),
                           "contested": result.diagnostics.contestedShare]))
        return BurstStacking.Output(url: url, report: report, result: result, reference: keepReference ? store.frame(store.referenceSlot) : nil)
    }
    #endif

    static func duration(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds.rounded())) s" }
        let minutes = seconds / 60
        if minutes < 90 { return "\(Int(minutes.rounded())) min" }
        return String(format: "%.1f h", minutes / 60)
    }
}
